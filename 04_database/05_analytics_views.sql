BEGIN;

DROP MATERIALIZED VIEW IF EXISTS analytics.mv_monthly_summary CASCADE;
DROP MATERIALIZED VIEW IF EXISTS analytics.mv_pareto_products CASCADE;
DROP MATERIALIZED VIEW IF EXISTS analytics.mv_product_health_score CASCADE;
DROP MATERIALIZED VIEW IF EXISTS analytics.mv_store_health_score CASCADE;
DROP VIEW IF EXISTS analytics.v_data_quality_summary CASCADE;
DROP VIEW IF EXISTS analytics.v_pipeline_freshness CASCADE;
DROP VIEW IF EXISTS analytics.v_rejected_records_detail CASCADE;

CREATE MATERIALIZED VIEW analytics.mv_monthly_summary AS
WITH monthly_base AS (
    SELECT
        d.year,
        d.month,
        d.month_name,
        (d.year * 100 + d.month) AS year_month,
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
    GROUP BY d.year, d.month, d.month_name
),
monthly_windowed AS (
    SELECT
        m.*,
        round(m.gross_profit / NULLIF(m.total_revenue, 0) * 100, 2) AS gross_margin_pct,
        LAG(m.total_revenue) OVER (ORDER BY m.year, m.month) AS prev_month_revenue,
        round(
            avg(m.total_revenue) OVER (
                ORDER BY m.year, m.month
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
        WHEN cumulative_revenue_pct <= 80.00 THEN 'A (Top 80%)'
        WHEN cumulative_revenue_pct <= 95.00 THEN 'B (80-95%)'
        ELSE 'C (95-100%)'
    END AS pareto_tier
FROM product_pareto
ORDER BY total_revenue DESC, product_key;

CREATE UNIQUE INDEX mv_pareto_products_pk_idx
    ON analytics.mv_pareto_products (product_key);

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
        coalesce(round(pm.gross_profit / NULLIF(pm.total_revenue, 0) * 100, 2), 0) AS margin_pct,
        CASE
            WHEN pm.total_orders = 0 THEN 100.00
            ELSE round((pm.total_orders - pm.review_rows)::numeric / pm.total_orders * 100, 2)
        END AS pass_rate_pct
    FROM product_metrics pm
),
product_scored AS (
    SELECT
        pr.*,
        round((PERCENT_RANK() OVER (ORDER BY pr.total_revenue) * 100)::numeric, 2) AS revenue_pct_rank,
        round((PERCENT_RANK() OVER (ORDER BY pr.margin_pct) * 100)::numeric, 2) AS margin_pct_rank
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
        WHEN health_score >= 70 THEN 'Healthy'
        WHEN health_score >= 40 THEN 'Watch'
        ELSE 'At Risk'
    END AS health_tier,
    DENSE_RANK() OVER (
        PARTITION BY category
        ORDER BY health_score DESC, total_revenue DESC
    ) AS category_health_rank
FROM product_final
ORDER BY health_score DESC, product_key;

CREATE UNIQUE INDEX mv_product_health_score_pk_idx
    ON analytics.mv_product_health_score (product_key);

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
        round(coalesce(avg(f.revenue), 0), 2) AS avg_ticket,
        count(*) FILTER (WHERE f.quality_status = 'REVIEW') AS review_rows
    FROM dw.dim_store s
    LEFT JOIN dw.fact_sales f ON f.store_key = s.store_key
    LEFT JOIN dw.dim_product p ON p.product_key = f.product_key
    GROUP BY s.store_key, s.store_id, s.store_name, s.city, s.region, s.store_type, s.opened_on
),
store_ratios AS (
    SELECT
        sm.*,
        CASE
            WHEN sm.total_orders = 0 THEN 100.00
            ELSE round((sm.total_orders - sm.review_rows)::numeric / sm.total_orders * 100, 2)
        END AS pass_rate_pct
    FROM store_metrics sm
),
store_scored AS (
    SELECT
        sr.*,
        round((PERCENT_RANK() OVER (ORDER BY sr.total_revenue) * 100)::numeric, 2) AS revenue_pct_rank,
        round((PERCENT_RANK() OVER (ORDER BY sr.avg_ticket) * 100)::numeric, 2) AS ticket_pct_rank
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
ORDER BY health_score DESC, store_key;

CREATE UNIQUE INDEX mv_store_health_score_pk_idx
    ON analytics.mv_store_health_score (store_key);

CREATE OR REPLACE VIEW analytics.v_data_quality_summary AS
WITH batch_runs AS (
    SELECT DISTINCT ON (batch_name)
        batch_name,
        load_mode AS last_load_mode,
        loaded_at AS last_loaded_at,
        accepted_rows,
        review_rows,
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
    FROM audit.dq_checks_log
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
    coalesce(br.accepted_rows, 0) AS last_accepted_rows,
    coalesce(br.review_rows, 0) AS last_review_rows,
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

CREATE OR REPLACE VIEW analytics.v_pipeline_freshness AS
WITH latest_run AS (
    SELECT
        run_id,
        batch_name,
        load_mode,
        loaded_at,
        sales_inserted,
        rejected_rows
    FROM audit.etl_run_log
    ORDER BY run_id DESC
    LIMIT 1
),
latest_failure AS (
    SELECT
        batch_name,
        exception_type,
        sqlstate,
        failed_at
    FROM audit.failed_loads
    ORDER BY failure_id DESC
    LIMIT 1
),
dw_totals AS (
    SELECT
        count(*) AS total_dw_sales,
        count(*) FILTER (WHERE quality_status = 'PASS') AS total_dw_pass_sales,
        count(*) FILTER (WHERE quality_status = 'REVIEW') AS total_dw_review_sales,
        max(d.date) AS max_sales_date
    FROM dw.fact_sales f
    JOIN dw.dim_date d ON d.date_key = f.date_key
)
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
    (SELECT count(*) FROM audit.failed_loads) AS total_failed_loads,
    lf.batch_name AS latest_failure_batch,
    lf.exception_type AS latest_failure_type,
    lf.sqlstate AS latest_failure_sqlstate,
    lf.failed_at AS latest_failure_at,
    CASE
        WHEN lr.run_id IS NULL THEN 'UNINITIALIZED'
        WHEN lf.failed_at IS NOT NULL AND lf.failed_at > lr.loaded_at THEN 'ATTENTION_REQUIRED'
        ELSE 'HEALTHY'
    END AS pipeline_status
FROM dw_totals dt
LEFT JOIN latest_run lr ON true
LEFT JOIN latest_failure lf ON true;

CREATE OR REPLACE VIEW analytics.v_rejected_records_detail AS
SELECT
    r.rejection_id,
    r.batch_name,
    r.sale_id,
    r.rejection_reason,
    (r.payload ->> 'store_key') AS store_key,
    (r.payload ->> 'product_key') AS product_key,
    (r.payload ->> 'date_key') AS date_key,
    (r.payload ->> 'quantity') AS raw_quantity,
    (r.payload ->> 'discount_pct') AS raw_discount_pct,
    (r.payload ->> 'unit_price') AS raw_unit_price,
    (r.payload ->> 'revenue') AS raw_revenue,
    (r.payload ->> 'business_check') AS business_check,
    (r.payload ->> 'revenue_check') AS revenue_check,
    (r.payload ->> 'quality_status') AS quality_status,
    r.payload AS raw_payload_json,
    r.quarantined_at
FROM audit.rejected_records r
ORDER BY r.quarantined_at DESC, r.rejection_id DESC;

DO $grants$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'bi_analyst') THEN
        GRANT USAGE ON SCHEMA analytics TO bi_analyst;
        GRANT SELECT ON
            analytics.mv_monthly_summary,
            analytics.mv_pareto_products,
            analytics.mv_product_health_score,
            analytics.mv_store_health_score,
            analytics.v_data_quality_summary,
            analytics.v_pipeline_freshness,
            analytics.v_rejected_records_detail
        TO bi_analyst;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'auditor') THEN
        GRANT USAGE ON SCHEMA analytics TO auditor;
        GRANT SELECT ON
            analytics.v_data_quality_summary,
            analytics.v_pipeline_freshness,
            analytics.v_rejected_records_detail
        TO auditor;
    END IF;
END;
$grants$;

COMMIT;
