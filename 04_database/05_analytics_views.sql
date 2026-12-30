BEGIN;

-- This script can run again after a change of definition; then run 06_rbac_and_rls.sql and comments.sql again.
--   * Views and the procedure: CREATE OR REPLACE keeps their privileges and the objects that use them.
--   * Materialized views have no OR REPLACE: they are dropped, and their privileges with them.
-- Without CASCADE, a DROP stops if another object depends on the view, instead of removing that object
-- silently.
DROP MATERIALIZED VIEW IF EXISTS analytics.mv_monthly_summary, analytics.mv_pareto_products,
    analytics.mv_product_health_score, analytics.mv_store_health_score;

-- unique_customers cannot be added across months: the same customer can buy in several months.
-- Costs come from the current dim_product row (SCD Type 1), so profit is "at current cost".
CREATE MATERIALIZED VIEW analytics.mv_monthly_summary AS
WITH sold_months AS (
    SELECT
        date_trunc('month', d.date)::date AS month_start,
        count(*) AS total_orders,
        sum(f.quantity) AS total_units,
        count(DISTINCT f.customer_key) AS unique_customers,
        round(sum(f.revenue), 2) AS total_revenue,
        round(sum(f.quantity * p.unit_cost), 2) AS total_cost,
        round(sum(f.revenue - (f.quantity * p.unit_cost)), 2) AS gross_profit,
        round(avg(f.revenue), 2) AS avg_order_value,
        round(avg(f.discount_pct) * 100, 2) AS avg_discount_pct,
        count(*) FILTER (WHERE f.quality_status = 'REVIEW') AS review_rows
    FROM dw.fact_sales f
    JOIN dw.dim_date d ON d.date_key = f.date_key
    JOIN dw.dim_product p ON p.product_key = f.product_key
    GROUP BY 1
),
calendar AS (
    -- Every month between the first and the last sale. Without it, LAG and the 3-row window would
    -- silently jump over a month that has no sales.
    SELECT generate_series(min(month_start), max(month_start), interval '1 month')::date AS month_start
    FROM sold_months
),
monthly_base AS (
    -- A month without sales has zero orders and zero revenue. Its averages stay NULL: they do not exist.
    SELECT
        extract(year FROM c.month_start)::integer AS year,
        extract(month FROM c.month_start)::integer AS month,
        to_char(c.month_start, 'FMMonth') AS month_name,
        to_char(c.month_start, 'YYYYMM')::integer AS year_month,
        coalesce(s.total_orders, 0) AS total_orders,
        coalesce(s.total_units, 0) AS total_units,
        coalesce(s.unique_customers, 0) AS unique_customers,
        coalesce(s.total_revenue, 0) AS total_revenue,
        coalesce(s.total_cost, 0) AS total_cost,
        coalesce(s.gross_profit, 0) AS gross_profit,
        s.avg_order_value,
        s.avg_discount_pct,
        coalesce(s.review_rows, 0) AS review_rows
    FROM calendar c
    LEFT JOIN sold_months s USING (month_start)
),
monthly_windowed AS (
    SELECT
        m.*,
        round(m.gross_profit / NULLIF(m.total_revenue, 0) * 100, 2) AS gross_margin_pct,
        LAG(m.total_revenue) OVER (ORDER BY m.year_month) AS prev_month_revenue,
        round(
            avg(m.total_revenue) OVER (
                ORDER BY m.year_month
                ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
            ),
            2
        ) AS rolling_3m_avg_revenue,
        round(
            sum(m.total_revenue) OVER (
                PARTITION BY m.year
                ORDER BY m.month
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ),
            2
        ) AS ytd_cumulative_revenue,
        DENSE_RANK() OVER (
            PARTITION BY m.year
            ORDER BY m.total_revenue DESC
        ) AS revenue_rank_in_year
    FROM monthly_base m
)
SELECT
    year,
    month,
    month_name,
    year_month,
    total_orders,
    total_units,
    unique_customers,
    total_revenue,
    total_cost,
    gross_profit,
    gross_margin_pct,
    avg_order_value,
    avg_discount_pct,
    review_rows,
    prev_month_revenue,
    round(
        (total_revenue - prev_month_revenue) / NULLIF(prev_month_revenue, 0) * 100,
        2
    ) AS mom_revenue_growth_pct,
    rolling_3m_avg_revenue,
    ytd_cumulative_revenue,
    revenue_rank_in_year
FROM monthly_windowed
ORDER BY year, month;

CREATE UNIQUE INDEX mv_monthly_summary_ym_idx
    ON analytics.mv_monthly_summary (year_month);

-- Class A holds the products needed to reach 80% of revenue, including the one that crosses the line.
-- Ties are ordered by product_key, so the classes never depend on the physical row order.
CREATE MATERIALIZED VIEW analytics.mv_pareto_products AS
WITH product_totals AS (
    SELECT
        p.product_key,
        p.product_id,
        p.product_name,
        p.category,
        p.subcategory,
        p.brand,
        count(f.sale_id) AS total_orders,
        coalesce(sum(f.quantity), 0) AS total_units,
        round(coalesce(sum(f.revenue), 0), 2) AS total_revenue,
        round(coalesce(sum(f.revenue - (f.quantity * p.unit_cost)), 0), 2) AS gross_profit
    FROM dw.dim_product p
    LEFT JOIN dw.fact_sales f ON f.product_key = p.product_key
    GROUP BY p.product_key, p.product_id, p.product_name, p.category, p.subcategory, p.brand
),
product_pareto AS (
    SELECT
        pt.*,
        DENSE_RANK() OVER (ORDER BY pt.total_revenue DESC) AS revenue_rank,
        DENSE_RANK() OVER (PARTITION BY pt.category ORDER BY pt.total_revenue DESC) AS category_revenue_rank,
        round(
            pt.total_revenue / NULLIF(sum(pt.total_revenue) OVER (), 0) * 100,
            4
        ) AS revenue_share_pct,
        sum(pt.total_revenue) OVER (
            ORDER BY pt.total_revenue DESC, pt.product_key
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS cumulative_revenue,
        round(
            sum(pt.total_revenue) OVER (
                ORDER BY pt.total_revenue DESC, pt.product_key
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ) / NULLIF(sum(pt.total_revenue) OVER (), 0) * 100,
            2
        ) AS cumulative_revenue_pct
    FROM product_totals pt
)
SELECT
    product_key,
    product_id,
    product_name,
    category,
    subcategory,
    brand,
    total_orders,
    total_units,
    total_revenue,
    gross_profit,
    revenue_rank,
    category_revenue_rank,
    revenue_share_pct,
    cumulative_revenue,
    cumulative_revenue_pct,
    CASE
        -- Compare the share reached before this product, so the one that crosses 80% stays in A.
        WHEN cumulative_revenue - total_revenue < 0.80 * sum(total_revenue) OVER () THEN 'A (Top 80%)'
        WHEN cumulative_revenue - total_revenue < 0.95 * sum(total_revenue) OVER () THEN 'B (80-95%)'
        ELSE 'C (95-100%)'
    END AS pareto_tier
FROM product_pareto
ORDER BY total_revenue DESC, product_key;

CREATE UNIQUE INDEX mv_pareto_products_pk_idx
    ON analytics.mv_pareto_products (product_key);

-- Score = 45% revenue rank + 35% margin rank + 20% share of sales without a revenue alert.
-- A product without sales has no margin, no alert rate and no score: 'No data', never a perfect 100%.
CREATE MATERIALIZED VIEW analytics.mv_product_health_score AS
WITH product_metrics AS (
    SELECT
        p.product_key,
        p.product_id,
        p.product_name,
        p.category,
        p.subcategory,
        p.brand,
        p.unit_cost,
        p.list_price,
        count(f.sale_id) AS total_orders,
        coalesce(sum(f.quantity), 0) AS total_units,
        round(coalesce(sum(f.revenue), 0), 2) AS total_revenue,
        round(coalesce(sum(f.revenue - (f.quantity * p.unit_cost)), 0), 2) AS gross_profit,
        count(*) FILTER (WHERE f.quality_status = 'REVIEW') AS review_rows
    FROM dw.dim_product p
    LEFT JOIN dw.fact_sales f ON f.product_key = p.product_key
    GROUP BY p.product_key, p.product_id, p.product_name, p.category,
             p.subcategory, p.brand, p.unit_cost, p.list_price
),
product_ratios AS (
    SELECT
        pm.*,
        round(pm.gross_profit / NULLIF(pm.total_revenue, 0) * 100, 2) AS margin_pct,
        round((pm.total_orders - pm.review_rows)::numeric / NULLIF(pm.total_orders, 0) * 100, 2) AS pass_rate_pct
    FROM product_metrics pm
),
product_scored AS (
    SELECT
        pr.*,
        CASE WHEN pr.total_orders > 0 THEN round((PERCENT_RANK() OVER (
            PARTITION BY pr.total_orders > 0 ORDER BY pr.total_revenue) * 100)::numeric, 2) END AS revenue_pct_rank,
        CASE WHEN pr.total_orders > 0 THEN round((PERCENT_RANK() OVER (
            PARTITION BY pr.total_orders > 0 ORDER BY pr.margin_pct) * 100)::numeric, 2) END AS margin_pct_rank
    FROM product_ratios pr
),
product_final AS (
    SELECT
        ps.*,
        round(
            (0.45 * ps.revenue_pct_rank)
            + (0.35 * ps.margin_pct_rank)
            + (0.20 * ps.pass_rate_pct),
            2
        ) AS health_score
    FROM product_scored ps
)
SELECT
    product_key,
    product_id,
    product_name,
    category,
    subcategory,
    brand,
    unit_cost,
    list_price,
    total_orders,
    total_units,
    total_revenue,
    gross_profit,
    margin_pct,
    review_rows,
    pass_rate_pct,
    revenue_pct_rank,
    margin_pct_rank,
    health_score,
    CASE
        WHEN total_orders = 0 THEN 'No data'
        WHEN health_score >= 70 THEN 'Healthy'
        WHEN health_score >= 40 THEN 'Watch'
        ELSE 'At Risk'
    END AS health_tier,
    DENSE_RANK() OVER (
        PARTITION BY category
        ORDER BY health_score DESC NULLS LAST, total_revenue DESC
    ) AS category_health_rank
FROM product_final
ORDER BY health_score DESC NULLS LAST, product_key;

CREATE UNIQUE INDEX mv_product_health_score_pk_idx
    ON analytics.mv_product_health_score (product_key);

-- Score = 50% revenue rank + 30% average ticket rank + 20% share of sales without a revenue alert.
CREATE MATERIALIZED VIEW analytics.mv_store_health_score AS
WITH store_metrics AS (
    SELECT
        s.store_key,
        s.store_id,
        s.store_name,
        s.city,
        s.region,
        s.store_type,
        s.opened_on,
        count(f.sale_id) AS total_orders,
        coalesce(sum(f.quantity), 0) AS total_units,
        count(DISTINCT f.customer_key) AS unique_customers,
        round(coalesce(sum(f.revenue), 0), 2) AS total_revenue,
        round(coalesce(sum(f.revenue - (f.quantity * p.unit_cost)), 0), 2) AS gross_profit,
        round(avg(f.revenue), 2) AS avg_ticket,
        count(*) FILTER (WHERE f.quality_status = 'REVIEW') AS review_rows
    FROM dw.dim_store s
    LEFT JOIN dw.fact_sales f ON f.store_key = s.store_key
    LEFT JOIN dw.dim_product p ON p.product_key = f.product_key
    GROUP BY s.store_key, s.store_id, s.store_name, s.city, s.region, s.store_type, s.opened_on
),
store_ratios AS (
    SELECT
        sm.*,
        round((sm.total_orders - sm.review_rows)::numeric / NULLIF(sm.total_orders, 0) * 100, 2) AS pass_rate_pct
    FROM store_metrics sm
),
store_scored AS (
    SELECT
        sr.*,
        CASE WHEN sr.total_orders > 0 THEN round((PERCENT_RANK() OVER (
            PARTITION BY sr.total_orders > 0 ORDER BY sr.total_revenue) * 100)::numeric, 2) END AS revenue_pct_rank,
        CASE WHEN sr.total_orders > 0 THEN round((PERCENT_RANK() OVER (
            PARTITION BY sr.total_orders > 0 ORDER BY sr.avg_ticket) * 100)::numeric, 2) END AS ticket_pct_rank
    FROM store_ratios sr
),
store_final AS (
    SELECT
        ss.*,
        round(
            (0.50 * ss.revenue_pct_rank)
            + (0.30 * ss.ticket_pct_rank)
            + (0.20 * ss.pass_rate_pct),
            2
        ) AS health_score
    FROM store_scored ss
)
SELECT
    store_key,
    store_id,
    store_name,
    city,
    region,
    store_type,
    opened_on,
    total_orders,
    total_units,
    unique_customers,
    total_revenue,
    gross_profit,
    avg_ticket,
    review_rows,
    pass_rate_pct,
    revenue_pct_rank,
    ticket_pct_rank,
    health_score,
    CASE
        WHEN total_orders = 0 THEN 'No data'
        WHEN health_score >= 70 THEN 'Healthy'
        WHEN health_score >= 40 THEN 'Watch'
        ELSE 'At Risk'
    END AS health_tier,
    DENSE_RANK() OVER (
        PARTITION BY region
        ORDER BY total_revenue DESC
    ) AS region_revenue_rank,
    DENSE_RANK() OVER (ORDER BY total_revenue DESC) AS overall_revenue_rank
FROM store_final
ORDER BY health_score DESC NULLS LAST, store_key;

CREATE UNIQUE INDEX mv_store_health_score_pk_idx
    ON analytics.mv_store_health_score (store_key);

CREATE OR REPLACE VIEW analytics.v_data_quality_summary AS
WITH batch_runs AS (
    SELECT DISTINCT ON (batch_name)
        batch_name,
        load_mode AS last_load_mode,
        loaded_at AS last_loaded_at,
        staged_rows,
        accepted_rows,
        review_rows,
        reclassified_rows,
        sales_inserted,
        rejected_rows,
        quarantine_inserted
    FROM audit.etl_run_log
    ORDER BY batch_name, run_id DESC
),
run_counts AS (
    SELECT
        batch_name,
        count(*) AS total_runs,
        sum(sales_inserted) AS total_sales_inserted,
        sum(quarantine_inserted) AS total_quarantine_inserted
    FROM audit.etl_run_log
    GROUP BY batch_name
),
dq_agg AS (
    SELECT
        batch_name,
        count(*) AS dq_checks_total,
        count(*) FILTER (WHERE status = 'PASS') AS dq_checks_passed,
        count(*) FILTER (WHERE status = 'FAIL') AS dq_checks_failed,
        max(checked_at) AS last_checked_at
    FROM (
        -- Keep the latest result of each check: a replay runs the same rules again, it does not add rules.
        SELECT DISTINCT ON (batch_name, check_name) *
        FROM audit.dq_checks_log
        ORDER BY batch_name, check_name, check_id DESC
    ) latest_checks
    GROUP BY batch_name
),
quarantine_agg AS (
    SELECT
        batch_name,
        count(*) AS quarantined_records_logged
    FROM audit.rejected_records
    GROUP BY batch_name
)
SELECT
    coalesce(br.batch_name, dq.batch_name, qa.batch_name) AS batch_name,
    br.last_load_mode,
    br.last_loaded_at,
    coalesce(rc.total_runs, 0) AS total_runs,
    coalesce(br.staged_rows, 0) AS last_staged_rows,
    coalesce(br.accepted_rows, 0) AS last_accepted_rows,
    coalesce(br.review_rows, 0) AS last_review_rows,
    coalesce(br.reclassified_rows, 0) AS last_reclassified_rows,
    coalesce(rc.total_sales_inserted, 0) AS total_sales_inserted,
    coalesce(br.rejected_rows, 0) AS last_rejected_rows,
    round(
        coalesce(br.rejected_rows, 0)::numeric
        / NULLIF(coalesce(br.accepted_rows, 0) + coalesce(br.rejected_rows, 0), 0) * 100,
        2
    ) AS quarantine_rate_pct,
    coalesce(rc.total_quarantine_inserted, 0) AS total_quarantine_inserted,
    coalesce(qa.quarantined_records_logged, 0) AS quarantined_records_logged,
    coalesce(dq.dq_checks_total, 0) AS dq_checks_total,
    coalesce(dq.dq_checks_passed, 0) AS dq_checks_passed,
    coalesce(dq.dq_checks_failed, 0) AS dq_checks_failed,
    dq.last_checked_at,
    CASE
        WHEN coalesce(dq.dq_checks_total, 0) = 0 THEN 'NO_CHECKS'
        WHEN coalesce(dq.dq_checks_failed, 0) = 0 THEN 'PASS'
        ELSE 'FAIL'
    END AS dq_gate_status
FROM batch_runs br
FULL OUTER JOIN dq_agg dq ON dq.batch_name = br.batch_name
FULL OUTER JOIN quarantine_agg qa ON qa.batch_name = coalesce(br.batch_name, dq.batch_name)
LEFT JOIN run_counts rc ON rc.batch_name = coalesce(br.batch_name, dq.batch_name, qa.batch_name)
ORDER BY br.last_loaded_at DESC NULLS LAST, batch_name;

-- One row with four separate facts: the last attempt, the last load, the last quality gate and the last
-- refresh of the materialized views.
--
-- publication_status   UNINITIALIZED    nothing has been loaded, or the views were never refreshed
--                      REFRESH_PENDING  the warehouse changed since the views were refreshed
--                      REFRESHED        the views show the current warehouse
-- pipeline_status      UNINITIALIZED       nothing has been loaded
--                      FAILED              the latest event is a failure that no later run has cleared
--                      ATTENTION_REQUIRED  a later run succeeded, but an older failure is still open
--                      REFRESH_PENDING     no open failure, but the views are behind the warehouse
--                      HEALTHY             no open failure and the views are current
--
-- A failure is cleared by a later load of the same batch, by a later refresh if the refresh had failed,
-- or by audit.resolve_failure(). A replay of another batch does not hide it.
-- SQL cannot see when Power BI imports the data. read_at is the time of the query itself: once imported,
-- it is the timestamp of the Power BI refresh.
CREATE OR REPLACE VIEW analytics.v_pipeline_freshness AS
WITH latest_run AS (
    SELECT * FROM audit.etl_run_log ORDER BY run_id DESC LIMIT 1
),
latest_change AS (
    SELECT max(run_id) AS run_id FROM audit.etl_run_log WHERE load_mode <> 'replay'
),
latest_refresh AS (
    SELECT r.*, l.batch_name FROM audit.dashboard_refresh_log r
    LEFT JOIN audit.etl_run_log l ON l.run_id = r.etl_run_id
    ORDER BY r.refresh_id DESC LIMIT 1
),
final_failures AS (
    SELECT f.*, f.resolved_at IS NULL AND NOT EXISTS (
            SELECT 1 FROM audit.etl_run_log l
            WHERE f.task_id <> 'refresh_dashboard'
              AND l.batch_name = f.batch_name AND l.loaded_at > f.failed_at
        ) AND NOT EXISTS (
            SELECT 1 FROM audit.dashboard_refresh_log r
            WHERE f.task_id = 'refresh_dashboard' AND r.refreshed_at > f.failed_at
        ) AS is_open
    FROM audit.failed_loads f
    WHERE f.final_failure
),
latest_failure AS (
    SELECT * FROM final_failures ORDER BY failure_id DESC LIMIT 1
),
dw_totals AS (
    SELECT
        count(*) AS total_dw_sales,
        count(*) FILTER (WHERE quality_status = 'PASS') AS total_dw_pass_sales,
        count(*) FILTER (WHERE quality_status = 'REVIEW') AS total_dw_review_sales,
        coalesce(sum(f.revenue), 0) AS total_dw_revenue,
        max(d.date) AS max_sales_date
    FROM dw.fact_sales f
    JOIN dw.dim_date d ON d.date_key = f.date_key
),
facts AS (
    SELECT
        lr.run_id AS latest_run_id,
        lr.batch_name AS latest_batch_name,
        lr.load_mode AS latest_load_mode,
        lr.loaded_at AS latest_loaded_at,
        round(extract(epoch FROM (clock_timestamp() - lr.loaded_at))::numeric / 3600.0, 2) AS hours_since_last_load,
        dt.max_sales_date,
        dt.total_dw_sales,
        dt.total_dw_pass_sales,
        dt.total_dw_review_sales,
        (SELECT count(*) FROM audit.rejected_records) AS total_quarantined_records,
        (SELECT count(*) FROM audit.dim_change_audit) AS total_dim_changes,
        (SELECT count(*) FROM final_failures) AS total_failed_loads,
        lf.batch_name AS latest_failure_batch,
        lf.exception_type AS latest_failure_type,
        lf.sqlstate AS latest_failure_sqlstate,
        lf.failed_at AS latest_failure_at,
        (SELECT count(*) FROM final_failures WHERE is_open) AS open_failures,
        greatest(lr.loaded_at, lf.failed_at) AS last_attempt_at,
        (SELECT max(g.checked_at) FROM (
            SELECT max(c.checked_at) AS checked_at FROM audit.dq_checks_log c
            GROUP BY c.batch_name, c.run_token HAVING bool_and(c.status = 'PASS')
        ) g) AS last_quality_pass_at,
        rf.batch_name AS published_batch_name,
        rf.refreshed_at AS last_refreshed_at,
        rf.fact_rows AS published_sales,
        rf.total_revenue AS published_revenue,
        CASE
            WHEN lr.run_id IS NULL OR rf.refresh_id IS NULL THEN 'UNINITIALIZED'
            WHEN rf.etl_run_id IS DISTINCT FROM lc.run_id OR rf.fact_rows <> dt.total_dw_sales
              OR rf.total_revenue <> dt.total_dw_revenue THEN 'REFRESH_PENDING'
            ELSE 'REFRESHED'
        END AS publication_status,
        lf.is_open AND lf.failed_at > greatest(lr.loaded_at, rf.refreshed_at) AS failed_last
    FROM dw_totals dt
    CROSS JOIN latest_change lc
    LEFT JOIN latest_run lr ON true
    LEFT JOIN latest_failure lf ON true
    LEFT JOIN latest_refresh rf ON true
)
SELECT
    latest_run_id, latest_batch_name, latest_load_mode, latest_loaded_at, hours_since_last_load,
    max_sales_date, total_dw_sales, total_dw_pass_sales, total_dw_review_sales,
    total_quarantined_records, total_dim_changes, total_failed_loads,
    latest_failure_batch, latest_failure_type, latest_failure_sqlstate, latest_failure_at,
    CASE
        WHEN latest_run_id IS NULL AND open_failures = 0 THEN 'UNINITIALIZED'
        WHEN latest_run_id IS NULL OR failed_last THEN 'FAILED'
        WHEN open_failures > 0 THEN 'ATTENTION_REQUIRED'
        WHEN publication_status <> 'REFRESHED' THEN 'REFRESH_PENDING'
        ELSE 'HEALTHY'
    END AS pipeline_status,
    publication_status, open_failures, last_attempt_at, last_quality_pass_at, published_batch_name,
    last_refreshed_at, published_sales, published_revenue, clock_timestamp() AS read_at
FROM facts;

-- raw_* columns show the line of the delivered CSV file. value_origin says when that line was not staged
-- (strict mode without the raw file); the values are then those written by KNIME.
CREATE OR REPLACE VIEW analytics.v_rejected_records_detail AS
SELECT
    r.rejection_id,
    r.batch_name,
    r.sale_id,
    r.rejection_reason,
    v.origin ->> 'store_key' AS store_key,
    v.origin ->> 'product_key' AS product_key,
    v.origin ->> 'date_key' AS date_key,
    v.origin ->> 'quantity' AS raw_quantity,
    v.origin ->> 'discount_pct' AS raw_discount_pct,
    v.origin ->> 'unit_price' AS raw_unit_price,
    v.origin ->> 'revenue' AS raw_revenue,
    r.payload ->> 'business_check' AS business_check,
    r.payload ->> 'revenue_check' AS revenue_check,
    r.payload ->> 'quality_status' AS quality_status,
    v.origin AS raw_payload_json,
    r.quarantined_at,
    r.source_row,
    CASE WHEN r.raw_payload IS NULL THEN 'KNIME_OUTPUT' ELSE 'RAW_FILE' END AS value_origin
FROM audit.rejected_records r
CROSS JOIN LATERAL (SELECT coalesce(r.raw_payload, r.payload)) v(origin)
ORDER BY r.quarantined_at DESC, r.rejection_id DESC;

-- Publish the current warehouse to the four dashboard views, all or none, in the caller's transaction.
-- The SHARE lock keeps the warehouse still while they are rebuilt, so they show the same state; readers
-- are not blocked. CONCURRENTLY keeps the previous contents readable until COMMIT and needs the unique
-- index of each view. This does not refresh the Power BI file.
CREATE OR REPLACE PROCEDURE analytics.refresh_dashboard(p_run_token text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO pg_catalog, pg_temp
AS $procedure$
DECLARE
    v_views constant text[] := ARRAY['mv_monthly_summary', 'mv_pareto_products',
        'mv_product_health_score', 'mv_store_health_score'];
    v_view text;
    v_started timestamptz := clock_timestamp();
    v_warehouse record;
    v_published record;
BEGIN
    LOCK TABLE dw.dim_date, dw.dim_product, dw.dim_store, dw.fact_sales IN SHARE MODE;
    SELECT count(*) AS sales, coalesce(sum(revenue), 0) AS revenue INTO v_warehouse FROM dw.fact_sales;

    FOREACH v_view IN ARRAY v_views LOOP
        EXECUTE format('REFRESH MATERIALIZED VIEW CONCURRENTLY analytics.%I', v_view);
        EXECUTE format('SELECT coalesce(sum(total_orders), 0) AS sales, coalesce(sum(total_revenue), 0) AS revenue
            FROM analytics.%I', v_view) INTO v_published;
        IF v_published.sales <> v_warehouse.sales OR v_published.revenue <> round(v_warehouse.revenue, 2) THEN
            RAISE EXCEPTION '% shows % sales and % of revenue, the warehouse holds % and %', v_view,
                v_published.sales, v_published.revenue, v_warehouse.sales, round(v_warehouse.revenue, 2);
        END IF;
        RAISE NOTICE 'Refreshed analytics.%: % sales', v_view, v_published.sales;
    END LOOP;

    INSERT INTO audit.dashboard_refresh_log (etl_run_id, run_token, fact_rows, total_revenue, started_at)
    SELECT max(run_id), p_run_token, v_warehouse.sales, v_warehouse.revenue, v_started
    FROM audit.etl_run_log WHERE load_mode <> 'replay';
END;
$procedure$;

REVOKE EXECUTE ON PROCEDURE analytics.refresh_dashboard(text) FROM PUBLIC;

COMMIT;
