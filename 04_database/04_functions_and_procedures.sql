-- Error codes raised on purpose by this project:
--   RP001  staging is not owned, or not validated, by the calling run
--   RP002  the batch breaks the source contract (name or content already used)
--   RP003  the batch would restore values that a later batch replaced
BEGIN;

-- The four functions below return NULL instead of an error, so that one unreadable value sends one
-- row to quarantine. They accept finite numbers below 10^12 with at most
-- 8 decimals: 'abc', 'NaN', 'Infinity', '1e9999999' and '1e-90' give NULL.
CREATE FUNCTION staging.safe_numeric(p_value text) RETURNS numeric
LANGUAGE sql STABLE PARALLEL SAFE
AS $function$
    SELECT CASE WHEN length(btrim(p_value)) <= 40
                 AND btrim(p_value) ~ '^[-+]?[0-9]+([.][0-9]+)?([eE][-+]?[0-9]{1,2})?$'
                 AND pg_input_is_valid(btrim(p_value), 'numeric(20,8)')
                THEN CASE WHEN scale(trim_scale(btrim(p_value)::numeric)) <= 8
                          THEN btrim(p_value)::numeric END END;
$function$;

-- '1', ' 1 ', '001' and '1.0' are the same key. '1.5' and '1e3' are not keys.
CREATE FUNCTION staging.safe_bigint(p_value text) RETURNS bigint
LANGUAGE sql STABLE PARALLEL SAFE
AS $function$
    SELECT CASE WHEN btrim(p_value) ~ '^[-+]?[0-9]{1,18}([.]0+)?$'
                THEN split_part(btrim(p_value), '.', 1)::bigint END;
$function$;

CREATE FUNCTION staging.safe_integer(p_value text) RETURNS integer
LANGUAGE sql STABLE PARALLEL SAFE
AS $function$
    SELECT CASE WHEN btrim(p_value) ~ '^[-+]?[0-9]{1,9}([.]0+)?$'
                THEN split_part(btrim(p_value), '.', 1)::integer
                WHEN staging.safe_bigint(p_value) BETWEEN -2147483648 AND 2147483647
                THEN staging.safe_bigint(p_value)::integer END;
$function$;

-- The pattern refuses the words that PostgreSQL also reads as a time, such as 'now'.
CREATE FUNCTION staging.safe_time(p_value text) RETURNS time
LANGUAGE sql STABLE PARALLEL SAFE
AS $function$
    SELECT CASE WHEN btrim(p_value) ~ '^[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]{1,6})?$'
                 AND pg_input_is_valid(btrim(p_value), 'time')
                THEN btrim(p_value)::time END;
$function$;

-- Lock staging in one fixed order and check who owns its contents. Called by the quality gate and by
-- the load, so both work on the same rows until their transaction ends.
CREATE FUNCTION staging.claim_batch(p_batch_name text, p_run_token text) RETURNS staging.stg_batch
LANGUAGE plpgsql SET search_path TO pg_catalog, pg_temp
AS $function$
DECLARE
    v_owner staging.stg_batch%ROWTYPE;
BEGIN
    LOCK TABLE staging.stg_batch, staging.stg_dim_date, staging.stg_dim_product, staging.stg_dim_store,
        staging.stg_fact_sales, staging.stg_raw_sales IN SHARE ROW EXCLUSIVE MODE;
    SELECT * INTO v_owner FROM staging.stg_batch;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Staging is empty: no batch has been staged' USING ERRCODE = 'RP001';
    ELSIF v_owner.batch_name <> p_batch_name THEN
        RAISE EXCEPTION 'Staging holds batch %, not %', v_owner.batch_name, p_batch_name
            USING ERRCODE = 'RP001', HINT = 'Another run replaced the staging rows. Start this batch again.';
    ELSIF v_owner.run_token <> p_run_token THEN
        RAISE EXCEPTION 'Staging of batch % belongs to run %, not %', p_batch_name,
            v_owner.run_token, p_run_token
            USING ERRCODE = 'RP001', HINT = 'Another run replaced the staging rows. Start this batch again.';
    END IF;
    RETURN v_owner;
END;
$function$;

-- Data profiling: one row per column, found in the catalogue so that a new column is included.
CREATE FUNCTION staging.profile_table(p_table text)
RETURNS TABLE (column_name text, data_type text, total_rows bigint, missing_rows bigint, distinct_values bigint)
LANGUAGE plpgsql STABLE SET search_path TO pg_catalog, pg_temp
AS $function$
DECLARE
    v_column record;
BEGIN
    FOR v_column IN
        SELECT c.column_name AS name, c.data_type AS type
        FROM information_schema.columns c
        WHERE c.table_schema = 'staging' AND c.table_name = p_table
        ORDER BY c.ordinal_position
    LOOP
        column_name := v_column.name;
        data_type := v_column.type;
        EXECUTE format(
            'SELECT count(*), count(*) FILTER (WHERE nullif(btrim(%1$I::text), '''') IS NULL),
                    count(DISTINCT %1$I) FROM staging.%2$I', v_column.name, p_table)
            INTO total_rows, missing_rows, distinct_values;
        RETURN NEXT;
    END LOOP;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No table named % in schema staging', p_table;
    END IF;
END;
$function$;

-- Row-level rules. A faulty row becomes REJECT with its reason; the other rows of the batch still load.
-- KNIME already checked the values of each line. The rules are applied again here because PostgreSQL is
-- the last gate, and it alone knows the warehouse.
CREATE FUNCTION staging.apply_sql_rules(p_allow_revert boolean DEFAULT false)
RETURNS TABLE (rejection_reason text, rejected_rows bigint)
LANGUAGE plpgsql SET search_path TO pg_catalog, pg_temp
AS $function$
BEGIN
    WITH typed AS (
        SELECT f.staging_row, f.quality_status, btrim(f.category) AS category,
            staging.safe_bigint(f.sale_id)       AS sale_id,
            staging.safe_integer(f.customer_key) AS customer_key,
            staging.safe_integer(f.store_key)    AS store_key,
            staging.safe_integer(f.product_key)  AS product_key,
            staging.safe_integer(f.date_key)     AS date_key,
            staging.safe_numeric(f.quantity)     AS quantity,
            staging.safe_integer(f.quantity)     AS whole_quantity,
            staging.safe_numeric(f.discount_pct) AS discount_pct,
            staging.safe_numeric(f.revenue)      AS revenue,
            staging.safe_numeric(f.unit_price)   AS unit_price,
            staging.safe_time(f.time_of_day)     AS time_of_day,
            -- 80009 and 080009 are one identifier. The first line of the raw file is kept.
            row_number() OVER (PARTITION BY staging.safe_bigint(f.sale_id)
                ORDER BY f.source_row NULLS LAST, f.staging_row) AS occurrence
        FROM staging.stg_fact_sales f
    ), verdict AS (
        SELECT t.staging_row,
            CASE
                WHEN t.sale_id IS NULL OR t.customer_key IS NULL OR t.store_key IS NULL
                  OR t.product_key IS NULL OR t.date_key IS NULL
                  OR least(t.sale_id, t.customer_key) <= 0 THEN 'MISSING_OR_INVALID_KEY'
                WHEN t.quantity IS NULL OR t.discount_pct IS NULL
                  OR t.revenue IS NULL OR t.unit_price IS NULL THEN 'MISSING_OR_INVALID_MEASURE'
                WHEN t.occurrence > 1 THEN 'DUPLICATE_SALE_ID'
                WHEN t.whole_quantity IS NULL OR t.whole_quantity <= 0 THEN 'INVALID_QUANTITY'
                WHEN t.discount_pct NOT BETWEEN 0 AND 0.30 THEN 'INVALID_DISCOUNT'
                WHEN t.unit_price <= 0 THEN 'INVALID_UNIT_PRICE'
                WHEN t.revenue <= 0 THEN 'INVALID_REVENUE'
                WHEN t.time_of_day IS NULL THEN 'INVALID_TIME'
                WHEN sp.product_key IS NULL AND dp.product_key IS NULL THEN 'ORPHAN_PRODUCT_KEY'
                WHEN ss.store_key IS NULL AND ds.store_key IS NULL THEN 'ORPHAN_STORE_KEY'
                WHEN sd.date_key IS NULL AND dd.date_key IS NULL THEN 'ORPHAN_DATE_KEY'
                -- The product row of this batch, if any, is the one the sale will reference.
                WHEN t.category IS DISTINCT FROM coalesce(sp.category_clean, btrim(sp.category), dp.category)
                    THEN 'CATEGORY_MISMATCH'
                WHEN old.sale_id IS NOT NULL
                  AND (old.customer_key, old.store_key, old.product_key, old.date_key)
                      IS DISTINCT FROM (t.customer_key, t.store_key, t.product_key, t.date_key)
                    THEN 'SALE_ID_REUSED'
                WHEN NOT p_allow_revert AND EXISTS (
                    SELECT 1 FROM audit.superseded_sales h
                    WHERE h.sale_id = t.sale_id
                      AND (h.quantity, h.unit_price, h.discount_pct, h.revenue, h.time_of_day)
                          = (t.quantity, t.unit_price, t.discount_pct, t.revenue, t.time_of_day)
                      AND (old.quantity, old.unit_price, old.discount_pct, old.revenue, old.time_of_day)
                          IS DISTINCT FROM
                          (t.quantity, t.unit_price, t.discount_pct, t.revenue, t.time_of_day)
                ) THEN 'STALE_SALE_VERSION'
            END AS reason
        FROM typed t
        LEFT JOIN staging.stg_dim_product sp ON sp.product_key = t.product_key
        LEFT JOIN dw.dim_product dp          ON dp.product_key = t.product_key
        LEFT JOIN staging.stg_dim_store ss   ON ss.store_key = t.store_key
        LEFT JOIN dw.dim_store ds            ON ds.store_key = t.store_key
        LEFT JOIN staging.stg_dim_date sd    ON sd.date_key = t.date_key
        LEFT JOIN dw.dim_date dd             ON dd.date_key = t.date_key
        LEFT JOIN dw.fact_sales old          ON old.sale_id = t.sale_id
        WHERE t.quality_status IN ('PASS', 'REVIEW')
    )
    UPDATE staging.stg_fact_sales f
    SET quality_status = 'REJECT', business_check = v.reason
    FROM verdict v
    WHERE f.staging_row = v.staging_row AND v.reason IS NOT NULL;

    RETURN QUERY
        SELECT f.business_check, count(*)
        FROM staging.stg_fact_sales f
        WHERE f.quality_status = 'REJECT'
        GROUP BY f.business_check
        ORDER BY f.business_check;
END;
$function$;

-- Previous versions of corrected sales, read from the audit trail.
CREATE VIEW audit.superseded_sales AS
SELECT sale_id,
    (old_values ->> 'quantity')::integer    AS quantity,
    (old_values ->> 'unit_price')::numeric  AS unit_price,
    (old_values ->> 'discount_pct')::numeric AS discount_pct,
    (old_values ->> 'revenue')::numeric     AS revenue,
    (old_values ->> 'time_of_day')::time    AS time_of_day
FROM audit.fact_change_audit;

-- Load one staged batch in one transaction. The caller must be in one of two situations:
--   * p_run_token given (Airflow and the task scripts): the quality gate validated these exact rows
--     for this run;
--   * p_run_token NULL (load_batch.py, strict mode): the rows were staged by this same transaction, so
--     nobody can have replaced them. An invalid row then stops the whole batch.
CREATE PROCEDURE dw.load_staged_batch(
    p_batch_name text, p_initial boolean DEFAULT false,
    p_run_token text DEFAULT NULL, p_allow_revert boolean DEFAULT false
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO pg_catalog, pg_temp
AS $procedure$
DECLARE
    v_owner staging.stg_batch%ROWTYPE;
    v_first_run audit.etl_run_log%ROWTYPE;
    v_run audit.etl_run_log%ROWTYPE;
    v_other_batch audit.etl_run_log.batch_name%TYPE;
    v_stale_product dw.dim_product.product_key%TYPE;
BEGIN
    IF p_batch_name IS NULL OR btrim(p_batch_name) = '' OR p_initial IS NULL OR p_allow_revert IS NULL THEN
        RAISE EXCEPTION 'Batch name and load mode are required' USING ERRCODE = 'invalid_parameter_value';
    END IF;

    -- Fixed lock order: staging, then the dimensions, then the facts. refresh_dashboard follows it too.
    v_owner := staging.claim_batch(p_batch_name,
        coalesce(p_run_token, (SELECT b.run_token FROM staging.stg_batch b)));
    LOCK TABLE dw.dim_date, dw.dim_product, dw.dim_store, dw.fact_sales IN SHARE ROW EXCLUSIVE MODE;

    IF p_run_token IS NOT NULL AND v_owner.validated_at IS NULL THEN
        RAISE EXCEPTION 'Staging of batch % has not passed the quality gate', p_batch_name USING ERRCODE = 'RP001';
    ELSIF p_run_token IS NULL AND v_owner.staged_xact <> pg_current_xact_id() THEN
        RAISE EXCEPTION 'Without a run token, batch % must be staged and loaded in one transaction', p_batch_name
            USING ERRCODE = 'RP001';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM staging.stg_dim_date
        UNION ALL SELECT 1 FROM staging.stg_dim_product
        UNION ALL SELECT 1 FROM staging.stg_dim_store
        UNION ALL SELECT 1 FROM staging.stg_fact_sales
    ) THEN
        RAISE EXCEPTION 'Empty staging batch' USING ERRCODE = 'RP002';
    END IF;

    -- Identify the contents, not the row order and not the verdicts: a replay must be recognised even if
    -- the warehouse has changed since. Duplicates count, because every row hash is kept.
    WITH staged_hashes AS (
        SELECT 'date' AS source_table, sha256(convert_to(to_jsonb(d)::text, 'UTF8')) AS row_hash
            FROM staging.stg_dim_date d
        UNION ALL SELECT 'product', sha256(convert_to(to_jsonb(p)::text, 'UTF8'))
            FROM staging.stg_dim_product p
        UNION ALL SELECT 'store', sha256(convert_to(to_jsonb(s)::text, 'UTF8'))
            FROM staging.stg_dim_store s
        UNION ALL SELECT 'sales', sha256(convert_to(jsonb_build_array(f.sale_id, f.customer_key,
                f.store_key, f.product_key, f.date_key, f.time_of_day, f.category, f.quantity,
                f.discount_pct, f.revenue, f.unit_price)::text, 'UTF8'))
            FROM staging.stg_fact_sales f
    )
    SELECT sha256(convert_to(string_agg(source_table || ':' || encode(row_hash, 'hex'), ','
        ORDER BY source_table, row_hash), 'UTF8')) INTO v_run.input_fingerprint
    FROM staged_hashes;

    SELECT * INTO v_first_run FROM audit.etl_run_log
    WHERE batch_name = p_batch_name AND load_mode <> 'replay';
    IF FOUND THEN
        IF v_first_run.input_fingerprint <> v_run.input_fingerprint THEN
            RAISE EXCEPTION 'Batch name already used with different staged rows: %', p_batch_name
                USING ERRCODE = 'RP002', HINT = 'A delivered batch never changes. Send corrections under a new name.';
        END IF;
        INSERT INTO audit.etl_run_log (batch_name, run_token, load_mode, input_fingerprint,
            date_rows_applied, product_rows_applied, store_rows_applied, staged_rows, accepted_rows,
            review_rows, reclassified_rows, rejected_rows, sales_inserted, sales_updated, sales_unchanged,
            quarantine_inserted)
        VALUES (p_batch_name, v_owner.run_token, 'replay', v_run.input_fingerprint, 0, 0, 0,
            v_first_run.staged_rows, v_first_run.accepted_rows, v_first_run.review_rows,
            v_first_run.reclassified_rows, v_first_run.rejected_rows, 0, 0, v_first_run.accepted_rows, 0);
        RETURN;
    END IF;

    SELECT l.batch_name INTO v_other_batch FROM audit.etl_run_log l
    WHERE l.input_fingerprint = v_run.input_fingerprint AND l.load_mode <> 'replay';
    IF FOUND THEN
        RAISE EXCEPTION 'Batch % has the same contents as batch %, already loaded', p_batch_name, v_other_batch
            USING ERRCODE = 'RP002';
    END IF;

    IF p_initial AND EXISTS (
        SELECT 1 FROM dw.dim_date
        UNION ALL SELECT 1 FROM dw.dim_product
        UNION ALL SELECT 1 FROM dw.dim_store
        UNION ALL SELECT 1 FROM dw.fact_sales
    ) THEN
        RAISE EXCEPTION 'Initial load requires empty warehouse tables' USING ERRCODE = 'RP002';
    END IF;

    IF EXISTS (SELECT 1 FROM staging.stg_fact_sales
        WHERE quality_status IS NULL OR quality_status NOT IN ('PASS', 'REVIEW', 'REJECT')
           OR (quality_status = 'REJECT' AND (business_check IS NULL OR business_check = 'OK'))
    ) THEN
        RAISE EXCEPTION 'Invalid KNIME quality status or missing rejection reason' USING ERRCODE = 'RP002';
    END IF;

    -- The status computed by KNIME is provisional. The amounts and the status that enter the warehouse
    -- are computed here, in exact decimal arithmetic, from the four original measures.
    CREATE TEMP TABLE incoming_sales (LIKE dw.fact_sales INCLUDING ALL) ON COMMIT DROP;
    INSERT INTO incoming_sales (
        sale_id, customer_key, store_key, product_key, date_key, time_of_day, category,
        quantity, discount_pct, revenue, unit_price, calculated_revenue, revenue_difference,
        business_check, revenue_check, quality_status
    )
    SELECT m.sale_id, m.customer_key, m.store_key, m.product_key, m.date_key, m.time_of_day, m.category,
        m.quantity, m.discount_pct, m.revenue, m.unit_price, c.calculated, d.difference, 'OK',
        dw.revenue_check(d.difference),
        CASE dw.revenue_check(d.difference) WHEN 'OK' THEN 'PASS' ELSE 'REVIEW' END
    FROM (
        SELECT staging.safe_bigint(sale_id) AS sale_id, staging.safe_integer(customer_key) AS customer_key,
            staging.safe_integer(store_key) AS store_key, staging.safe_integer(product_key) AS product_key,
            staging.safe_integer(date_key) AS date_key, staging.safe_time(time_of_day) AS time_of_day,
            btrim(category) AS category, staging.safe_integer(quantity) AS quantity,
            staging.safe_numeric(discount_pct) AS discount_pct, staging.safe_numeric(revenue) AS revenue,
            staging.safe_numeric(unit_price) AS unit_price
        FROM staging.stg_fact_sales
        WHERE quality_status IN ('PASS', 'REVIEW')
    ) m
    CROSS JOIN LATERAL (SELECT dw.calculate_revenue(m.quantity, m.unit_price, m.discount_pct)) c(calculated)
    CROSS JOIN LATERAL (SELECT abs(m.revenue - c.calculated)) d(difference);

    SELECT count(*), count(*) FILTER (WHERE quality_status = 'REVIEW')
        INTO v_run.accepted_rows, v_run.review_rows FROM incoming_sales;
    SELECT count(*), count(*) FILTER (WHERE quality_status = 'REJECT')
        INTO v_run.staged_rows, v_run.rejected_rows FROM staging.stg_fact_sales;
    SELECT count(*) INTO v_run.reclassified_rows
    FROM staging.stg_fact_sales f JOIN incoming_sales s ON s.sale_id = staging.safe_bigint(f.sale_id)
    WHERE f.quality_status IN ('PASS', 'REVIEW') AND f.quality_status <> s.quality_status;

    IF EXISTS (SELECT 1 FROM incoming_sales s JOIN dw.fact_sales f USING (sale_id)
        WHERE (s.customer_key, s.store_key, s.product_key, s.date_key)
            IS DISTINCT FROM (f.customer_key, f.store_key, f.product_key, f.date_key)
    ) THEN
        RAISE EXCEPTION 'Existing sale_id reused for a different sale' USING ERRCODE = 'RP002';
    END IF;

    INSERT INTO dw.dim_date AS d (date_key, date, year, quarter, month, month_name, week_of_year,
        day_of_month, day_of_week, day_name, is_weekend, is_holiday, holiday_name, fiscal_year,
        fiscal_quarter)
    SELECT date_key, CASE WHEN date = datedate_parsed THEN datedate_parsed END,
        year, quarter, month, month_name, week_of_year, day_of_month, day_of_week,
        day_name, is_weekend, is_holiday, holiday_name, fiscal_year, fiscal_quarter
    FROM staging.stg_dim_date
    ON CONFLICT (date_key) DO UPDATE SET
        (date, year, quarter, month, month_name, week_of_year, day_of_month, day_of_week,
         day_name, is_weekend, is_holiday, holiday_name, fiscal_year, fiscal_quarter) =
        (EXCLUDED.date, EXCLUDED.year, EXCLUDED.quarter, EXCLUDED.month, EXCLUDED.month_name,
         EXCLUDED.week_of_year, EXCLUDED.day_of_month, EXCLUDED.day_of_week, EXCLUDED.day_name,
         EXCLUDED.is_weekend, EXCLUDED.is_holiday, EXCLUDED.holiday_name, EXCLUDED.fiscal_year,
         EXCLUDED.fiscal_quarter)
    WHERE d IS DISTINCT FROM EXCLUDED;
    GET DIAGNOSTICS v_run.date_rows_applied = ROW_COUNT;

    CREATE TEMP TABLE incoming_products (LIKE dw.dim_product INCLUDING ALL) ON COMMIT DROP;
    INSERT INTO incoming_products (product_key, product_id, product_name, category, subcategory,
        brand, unit_cost, list_price)
    SELECT product_key, product_id, coalesce(product_name_clean, btrim(product_name)),
        coalesce(category_clean, btrim(category)), coalesce(subcategory_clean, btrim(subcategory)),
        coalesce(brand_clean, btrim(brand)), unit_cost, list_price
    FROM staging.stg_dim_product;

    -- The files carry no version or timestamp. A product row equal to a version already replaced is
    -- therefore treated as an old file delivered late, unless the operator says it is a real reversal.
    IF NOT p_allow_revert THEN
        SELECT i.product_key INTO v_stale_product
        FROM incoming_products i
        JOIN dw.dim_product d USING (product_key)
        JOIN audit.dim_change_audit h ON h.product_key = i.product_key AND h.old_values = to_jsonb(i)
        WHERE ROW(d.*) IS DISTINCT FROM ROW(i.*)
        ORDER BY i.product_key LIMIT 1;
        IF FOUND THEN
            RAISE EXCEPTION 'Batch % would restore an older version of product %', p_batch_name, v_stale_product
                USING ERRCODE = 'RP003', HINT = 'If the reversal is intended, load it with the allow-revert option.';
        END IF;
        PERFORM 1 FROM incoming_sales s
        JOIN dw.fact_sales f USING (sale_id)
        JOIN audit.superseded_sales h ON h.sale_id = s.sale_id
            AND (h.quantity, h.unit_price, h.discount_pct, h.revenue, h.time_of_day)
                = (s.quantity, s.unit_price, s.discount_pct, s.revenue, s.time_of_day)
        WHERE ROW(f.*) IS DISTINCT FROM ROW(s.*);
        IF FOUND THEN
            RAISE EXCEPTION 'Batch % would restore an older version of a corrected sale', p_batch_name
                USING ERRCODE = 'RP003', HINT = 'If the reversal is intended, load it with the allow-revert option.';
        END IF;
    END IF;

    PERFORM set_config('retail_audit.batch_name', p_batch_name, true);
    INSERT INTO dw.dim_product AS d (product_key, product_id, product_name, category, subcategory,
        brand, unit_cost, list_price)
    SELECT product_key, product_id, product_name, category, subcategory, brand, unit_cost, list_price
    FROM incoming_products
    ON CONFLICT (product_key) DO UPDATE SET
        (product_id, product_name, category, subcategory, brand, unit_cost, list_price) =
        (EXCLUDED.product_id, EXCLUDED.product_name, EXCLUDED.category, EXCLUDED.subcategory,
         EXCLUDED.brand, EXCLUDED.unit_cost, EXCLUDED.list_price)
    WHERE d IS DISTINCT FROM EXCLUDED;
    GET DIAGNOSTICS v_run.product_rows_applied = ROW_COUNT;

    INSERT INTO dw.dim_store AS d (store_key, store_id, store_name, city, region, store_type, opened_on)
    SELECT store_key, store_id, store_name_clean, city_clean, region_clean, store_type_clean, opened_on
    FROM staging.stg_dim_store
    ON CONFLICT (store_key) DO UPDATE SET
        (store_id, store_name, city, region, store_type, opened_on) =
        (EXCLUDED.store_id, EXCLUDED.store_name, EXCLUDED.city, EXCLUDED.region,
         EXCLUDED.store_type, EXCLUDED.opened_on)
    WHERE d IS DISTINCT FROM EXCLUDED;
    GET DIAGNOSTICS v_run.store_rows_applied = ROW_COUNT;

    -- New sales and corrections alike.
    IF EXISTS (SELECT 1 FROM incoming_sales s JOIN dw.dim_product p USING (product_key)
        WHERE s.category IS DISTINCT FROM p.category
    ) THEN
        RAISE EXCEPTION 'Sale category differs from its product category' USING ERRCODE = 'RP002';
    END IF;

    SELECT count(*) INTO v_run.sales_unchanged
    FROM incoming_sales s JOIN dw.fact_sales f USING (sale_id)
    WHERE ROW(f.*) IS NOT DISTINCT FROM ROW(s.*);

    -- Same sale, corrected measures: update it. audit_sale_change keeps the previous values.
    UPDATE dw.fact_sales AS f SET
        time_of_day = s.time_of_day, category = s.category, quantity = s.quantity,
        discount_pct = s.discount_pct, revenue = s.revenue, unit_price = s.unit_price,
        calculated_revenue = s.calculated_revenue, revenue_difference = s.revenue_difference,
        business_check = s.business_check, revenue_check = s.revenue_check,
        quality_status = s.quality_status
    FROM incoming_sales s
    WHERE f.sale_id = s.sale_id AND ROW(f.*) IS DISTINCT FROM ROW(s.*);
    GET DIAGNOSTICS v_run.sales_updated = ROW_COUNT;

    INSERT INTO dw.fact_sales (sale_id, customer_key, store_key, product_key, date_key,
        time_of_day, category, quantity, discount_pct, revenue, unit_price,
        calculated_revenue, revenue_difference, business_check, revenue_check, quality_status)
    SELECT sale_id, customer_key, store_key, product_key, date_key,
        time_of_day, category, quantity, discount_pct, revenue, unit_price,
        calculated_revenue, revenue_difference, business_check, revenue_check, quality_status
    FROM incoming_sales
    ON CONFLICT (sale_id) DO NOTHING;
    GET DIAGNOSTICS v_run.sales_inserted = ROW_COUNT;
    PERFORM set_config('retail_audit.batch_name', '', true);

    -- One quarantine row per rejected occurrence, even when two occurrences are identical.
    INSERT INTO audit.rejected_records (batch_name, source_row, sale_id, rejection_reason, payload, raw_payload)
    SELECT p_batch_name, f.source_row, f.sale_id, f.business_check,
        to_jsonb(f) - ARRAY['staging_row', 'knime_row_id', 'source_row'], r.raw_values
    FROM staging.stg_fact_sales f
    LEFT JOIN staging.stg_raw_sales r USING (source_row)
    WHERE f.quality_status = 'REJECT'
    ORDER BY f.staging_row;
    GET DIAGNOSTICS v_run.quarantine_inserted = ROW_COUNT;

    -- The same equalities are CHECK constraints of audit.etl_run_log; this message names the numbers.
    IF v_run.staged_rows <> v_run.accepted_rows + v_run.rejected_rows
        OR v_run.accepted_rows <> v_run.sales_inserted + v_run.sales_updated + v_run.sales_unchanged
        OR v_run.rejected_rows <> v_run.quarantine_inserted THEN
        RAISE EXCEPTION 'Reconciliation failed: staged=%, accepted=% (new %, corrected %, unchanged %), rejected=%, quarantined=%',
            v_run.staged_rows, v_run.accepted_rows, v_run.sales_inserted, v_run.sales_updated,
            v_run.sales_unchanged, v_run.rejected_rows, v_run.quarantine_inserted;
    END IF;
    IF p_initial AND 0 IN (v_run.date_rows_applied, v_run.product_rows_applied,
        v_run.store_rows_applied, v_run.accepted_rows) THEN
        RAISE EXCEPTION 'Initial load requires date, product, store and sales rows' USING ERRCODE = 'RP002';
    END IF;

    INSERT INTO audit.etl_run_log (batch_name, run_token, load_mode, input_fingerprint,
        date_rows_applied, product_rows_applied, store_rows_applied, staged_rows, accepted_rows,
        review_rows, reclassified_rows, rejected_rows, sales_inserted, sales_updated, sales_unchanged,
        quarantine_inserted)
    VALUES (p_batch_name, v_owner.run_token, CASE WHEN p_initial THEN 'initial' ELSE 'incremental' END,
        v_run.input_fingerprint, v_run.date_rows_applied, v_run.product_rows_applied,
        v_run.store_rows_applied, v_run.staged_rows, v_run.accepted_rows, v_run.review_rows,
        v_run.reclassified_rows, v_run.rejected_rows, v_run.sales_inserted, v_run.sales_updated,
        v_run.sales_unchanged, v_run.quarantine_inserted);

    DROP TABLE incoming_sales, incoming_products;
END;
$procedure$;

-- Compare what each run declared with what the tables contain. Used by the audit_summary task.
CREATE FUNCTION audit.batch_reconciliation(p_batch_name text DEFAULT NULL)
RETURNS TABLE (batch_name text, runs bigint, staged_rows bigint, accepted_rows bigint, rejected_rows bigint,
    new_sales bigint, corrected_sales bigint, unchanged_sales bigint, quarantine_rows bigint, balanced boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO pg_catalog, pg_temp
AS $function$
BEGIN
    RETURN QUERY
        SELECT l.batch_name, (SELECT count(*) FROM audit.etl_run_log a WHERE a.batch_name = l.batch_name),
            l.staged_rows, l.accepted_rows, l.rejected_rows, l.sales_inserted, l.sales_updated,
            l.sales_unchanged, q.stored,
            l.staged_rows = l.accepted_rows + q.stored
                AND l.accepted_rows = l.sales_inserted + l.sales_updated + l.sales_unchanged
        FROM audit.etl_run_log l
        CROSS JOIN LATERAL (SELECT count(*) FROM audit.rejected_records r
            WHERE r.batch_name = l.batch_name) q(stored)
        WHERE l.load_mode <> 'replay' AND (p_batch_name IS NULL OR l.batch_name = p_batch_name)
        ORDER BY l.run_id;
END;
$function$;

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA staging, audit FROM PUBLIC;
REVOKE EXECUTE ON ALL PROCEDURES IN SCHEMA dw FROM PUBLIC;

COMMIT;
