BEGIN;

CREATE OR REPLACE PROCEDURE dw.load_staged_batch(p_batch_name text, p_initial boolean DEFAULT false)
LANGUAGE plpgsql AS $procedure$
DECLARE
    v_dates bigint;
    v_products bigint;
    v_stores bigint;
    v_accepted bigint;
    v_review bigint;
    v_sales bigint;
    v_rejected bigint;
    v_quarantined bigint;
    v_fingerprint bytea;
    v_prior_run audit.etl_run_log%ROWTYPE;
BEGIN
    IF p_batch_name IS NULL OR btrim(p_batch_name) = '' OR p_initial IS NULL THEN
        RAISE EXCEPTION 'Batch name and load mode are required';
    END IF;

    -- The caller truncates and fills staging in this same transaction.
    LOCK TABLE staging.stg_dim_date, staging.stg_dim_product, staging.stg_dim_store,
        staging.stg_fact_sales IN SHARE ROW EXCLUSIVE MODE;
    LOCK TABLE dw.dim_date, dw.dim_product, dw.dim_store, dw.fact_sales
        IN SHARE ROW EXCLUSIVE MODE;

    IF NOT EXISTS (
        SELECT 1 FROM staging.stg_dim_date
        UNION ALL SELECT 1 FROM staging.stg_dim_product
        UNION ALL SELECT 1 FROM staging.stg_dim_store
        UNION ALL SELECT 1 FROM staging.stg_fact_sales
    ) THEN
        RAISE EXCEPTION 'Empty staging batch';
    END IF;

    IF p_initial AND EXISTS (
        SELECT 1 FROM dw.dim_date
        UNION ALL SELECT 1 FROM dw.dim_product
        UNION ALL SELECT 1 FROM dw.dim_store
        UNION ALL SELECT 1 FROM dw.fact_sales
    ) THEN
        RAISE EXCEPTION 'Initial load requires empty warehouse tables';
    END IF;

    -- Hash the sorted row hashes so reordering does not change a batch's fingerprint.
    WITH staged_hashes AS (
        SELECT 'date' AS source_table, sha256(convert_to(to_jsonb(d)::text, 'UTF8')) AS row_hash
            FROM staging.stg_dim_date d
        UNION ALL SELECT 'product', sha256(convert_to(to_jsonb(p)::text, 'UTF8'))
            FROM staging.stg_dim_product p
        UNION ALL SELECT 'store', sha256(convert_to(to_jsonb(s)::text, 'UTF8'))
            FROM staging.stg_dim_store s
        UNION ALL SELECT 'sales', sha256(convert_to(to_jsonb(f)::text, 'UTF8'))
            FROM staging.stg_fact_sales f
    )
    SELECT sha256(convert_to(string_agg(source_table || ':' || encode(row_hash, 'hex'), ','
        ORDER BY source_table, row_hash), 'UTF8')) INTO v_fingerprint
    FROM staged_hashes;

    SELECT * INTO v_prior_run FROM audit.etl_run_log
    WHERE batch_name = p_batch_name ORDER BY run_id LIMIT 1;
    IF FOUND THEN
        IF v_prior_run.input_fingerprint IS DISTINCT FROM v_fingerprint THEN
            RAISE EXCEPTION 'Batch name already used with different staged rows: %', p_batch_name;
        END IF;

        -- An older replay must not undo a newer Type 1 product update.
        INSERT INTO audit.etl_run_log (batch_name, load_mode, input_fingerprint, date_rows_applied,
            product_rows_applied, store_rows_applied, accepted_rows, review_rows, sales_inserted,
            rejected_rows, quarantine_inserted)
        VALUES (p_batch_name, 'incremental', v_fingerprint, 0, 0, 0,
            v_prior_run.accepted_rows, v_prior_run.review_rows, 0, v_prior_run.rejected_rows, 0);
        RETURN;
    END IF;

    IF EXISTS (SELECT 1 FROM staging.stg_fact_sales
        WHERE quality_status IS NULL OR quality_status NOT IN ('PASS', 'REVIEW', 'REJECT')
           OR (quality_status = 'REJECT' AND (business_check IS NULL OR business_check = 'OK'))
    ) THEN
        RAISE EXCEPTION 'Invalid KNIME quality status or missing rejection reason';
    END IF;

    -- Validate every accepted row and duplicate key before handling replays.
    CREATE TEMP TABLE incoming_sales (LIKE dw.fact_sales INCLUDING ALL) ON COMMIT DROP;
    INSERT INTO incoming_sales (
        sale_id, customer_key, store_key, product_key, date_key, time_of_day, category,
        quantity, discount_pct, revenue, unit_price, calculated_revenue, revenue_difference,
        business_check, revenue_check, quality_status
    )
    SELECT sale_id::bigint, customer_key::integer, store_key::integer, product_key::integer,
        date_key::integer,
        CASE WHEN time_of_day::time = time_of_day_parsed::time THEN time_of_day::time END,
        category,
        CASE WHEN quantity::numeric = trunc(quantity::numeric) THEN quantity::numeric::integer END,
        discount_pct::numeric, revenue::numeric, unit_price::numeric, calculated_revenue::numeric,
        revenue_difference::numeric, business_check, revenue_check, quality_status
    FROM staging.stg_fact_sales
    WHERE quality_status IN ('PASS', 'REVIEW');

    SELECT count(*), count(*) FILTER (WHERE quality_status = 'REVIEW')
        INTO v_accepted, v_review FROM incoming_sales;
    SELECT count(*) INTO v_rejected FROM staging.stg_fact_sales WHERE quality_status = 'REJECT';

    IF EXISTS (SELECT 1 FROM incoming_sales s JOIN dw.fact_sales f USING (sale_id)
        WHERE ROW(s.*) IS DISTINCT FROM ROW(f.*)
    ) THEN
        RAISE EXCEPTION 'Existing sale_id has changed content';
    END IF;

    INSERT INTO dw.dim_date AS d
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
    GET DIAGNOSTICS v_dates = ROW_COUNT;

    CREATE TEMP TABLE incoming_products (LIKE dw.dim_product INCLUDING ALL) ON COMMIT DROP;
    INSERT INTO incoming_products
    SELECT product_key, product_id, coalesce(product_name_clean, btrim(product_name)),
        coalesce(category_clean, btrim(category)), coalesce(subcategory_clean, btrim(subcategory)),
        coalesce(brand_clean, btrim(brand)), unit_cost, list_price
    FROM staging.stg_dim_product;

    INSERT INTO audit.dim_change_audit (batch_name, product_key, old_values, new_values)
    SELECT p_batch_name, p.product_key, to_jsonb(d), to_jsonb(p)
    FROM incoming_products p JOIN dw.dim_product d USING (product_key)
    WHERE ROW(d.*) IS DISTINCT FROM ROW(p.*);

    INSERT INTO dw.dim_product AS d
    SELECT * FROM incoming_products
    ON CONFLICT (product_key) DO UPDATE SET
        (product_id, product_name, category, subcategory, brand, unit_cost, list_price) =
        (EXCLUDED.product_id, EXCLUDED.product_name, EXCLUDED.category, EXCLUDED.subcategory,
         EXCLUDED.brand, EXCLUDED.unit_cost, EXCLUDED.list_price)
    WHERE d IS DISTINCT FROM EXCLUDED;
    GET DIAGNOSTICS v_products = ROW_COUNT;

    INSERT INTO dw.dim_store AS d
    SELECT store_key, store_id, store_name_clean, city_clean, region_clean, store_type_clean, opened_on
    FROM staging.stg_dim_store
    ON CONFLICT (store_key) DO UPDATE SET
        (store_id, store_name, city, region, store_type, opened_on) =
        (EXCLUDED.store_id, EXCLUDED.store_name, EXCLUDED.city, EXCLUDED.region,
         EXCLUDED.store_type, EXCLUDED.opened_on)
    WHERE d IS DISTINCT FROM EXCLUDED;
    GET DIAGNOSTICS v_stores = ROW_COUNT;

    IF EXISTS (SELECT 1 FROM incoming_sales s JOIN dw.dim_product p USING (product_key)
        WHERE s.category IS DISTINCT FROM p.category
          AND NOT EXISTS (SELECT 1 FROM dw.fact_sales f WHERE f.sale_id = s.sale_id)
    ) THEN
        RAISE EXCEPTION 'New sale category differs from its product category';
    END IF;

    INSERT INTO dw.fact_sales
    SELECT * FROM incoming_sales
    ON CONFLICT (sale_id) DO NOTHING;
    GET DIAGNOSTICS v_sales = ROW_COUNT;

    WITH rejected AS (
        SELECT DISTINCT s.sale_id, s.business_check, to_jsonb(s) AS payload
        FROM staging.stg_fact_sales s
        WHERE s.quality_status = 'REJECT'
    )
    INSERT INTO audit.rejected_records (batch_name, sale_id, rejection_reason, payload)
    SELECT p_batch_name, r.sale_id, r.business_check, r.payload
    FROM rejected r;
    GET DIAGNOSTICS v_quarantined = ROW_COUNT;

    IF p_initial AND (v_dates, v_products, v_stores, v_accepted, v_review, v_rejected)
        IS DISTINCT FROM (731::bigint, 400::bigint, 20::bigint, 43900::bigint, 253::bigint, 0::bigint) THEN
        RAISE EXCEPTION 'Initial counts differ from the Day 1 snapshot';
    END IF;

    INSERT INTO audit.etl_run_log (batch_name, load_mode, input_fingerprint, date_rows_applied, product_rows_applied,
        store_rows_applied, accepted_rows, review_rows, sales_inserted, rejected_rows, quarantine_inserted)
    VALUES (p_batch_name, CASE WHEN p_initial THEN 'initial' ELSE 'incremental' END, v_fingerprint,
        v_dates, v_products, v_stores, v_accepted, v_review, v_sales, v_rejected, v_quarantined);

    DROP TABLE incoming_sales, incoming_products;
END;
$procedure$;

COMMIT;
