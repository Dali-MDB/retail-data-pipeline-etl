\set ON_ERROR_STOP on

-- Chapter 05: an error after several writes undoes all of them (atomicity).
-- Run as the database owner after Day 1. Everything in this demo is rolled back.
BEGIN;
DO $demo$
DECLARE
    v_demo_sale_id constant bigint := 900000000000;
    v_before_price numeric;
    v_before_facts bigint;
    v_before_runs bigint;
    v_before_changes bigint;
    v_before_stage bigint;
    v_constraint text;
BEGIN
    SELECT list_price INTO STRICT v_before_price FROM dw.dim_product WHERE product_key = 1;
    SELECT count(*) INTO v_before_facts FROM dw.fact_sales;
    SELECT count(*) INTO v_before_runs FROM audit.etl_run_log;
    SELECT count(*) INTO v_before_changes FROM audit.dim_change_audit;
    SELECT count(*) INTO v_before_stage FROM staging.stg_fact_sales;
    IF EXISTS (SELECT 1 FROM dw.dim_product WHERE product_key = -1) OR
        EXISTS (SELECT 1 FROM dw.fact_sales WHERE sale_id = v_demo_sale_id) THEN
        RAISE EXCEPTION 'The demo identifiers are already in use';
    END IF;

    -- This exception block creates a subtransaction.
    BEGIN
        TRUNCATE staging.stg_batch, staging.stg_dim_date, staging.stg_dim_product,
            staging.stg_dim_store, staging.stg_fact_sales, staging.stg_raw_sales;
        INSERT INTO staging.stg_batch (batch_name, run_token) VALUES ('rollback-demo', 'rollback-demo');

        INSERT INTO staging.stg_dim_product
            (product_key, product_id, product_name, category, subcategory, brand, unit_cost, list_price)
        SELECT product_key, product_id, product_name, category, subcategory, brand, unit_cost, list_price + 1
        FROM dw.dim_product WHERE product_key = 1;

        INSERT INTO staging.stg_fact_sales
            (sale_id, customer_key, store_key, product_key, date_key, time_of_day, category,
             quantity, discount_pct, revenue, unit_price, time_of_day_parsed, business_check,
             calculated_revenue, revenue_difference, revenue_check, quality_status)
        SELECT v_demo_sale_id::text, customer_key::text, store_key::text, f.product_key::text,
            date_key::text, time_of_day::text, p.category, quantity::text, discount_pct::text,
            revenue::text, unit_price::text, time_of_day::text, business_check,
            calculated_revenue::text, revenue_difference::text, revenue_check, quality_status
        FROM dw.fact_sales f JOIN dw.dim_product p USING (product_key)
        ORDER BY sale_id LIMIT 1;

        CALL dw.load_staged_batch('rollback-demo', false);
        IF NOT EXISTS (SELECT 1 FROM dw.fact_sales WHERE sale_id = v_demo_sale_id)
            OR (SELECT list_price FROM dw.dim_product WHERE product_key = 1) <> v_before_price + 1
            OR (SELECT count(*) FROM audit.etl_run_log) <> v_before_runs + 1
            OR (SELECT count(*) FROM audit.dim_change_audit) <> v_before_changes + 1 THEN
            RAISE EXCEPTION 'Expected a new sale, a price change and audit rows before the error';
        END IF;

        UPDATE dw.fact_sales SET product_key = -1 WHERE sale_id = v_demo_sale_id;
        RAISE EXCEPTION 'Expected a product foreign-key error';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fact_sales_product_key_fkey' THEN
            RAISE;
        END IF;
        RAISE NOTICE 'Caught product foreign-key violation after the sale and price update';
    END;

    IF EXISTS (SELECT 1 FROM dw.fact_sales WHERE sale_id = v_demo_sale_id)
        OR (SELECT count(*) FROM dw.fact_sales) <> v_before_facts
        OR (SELECT list_price FROM dw.dim_product WHERE product_key = 1) <> v_before_price
        OR (SELECT count(*) FROM audit.etl_run_log) <> v_before_runs
        OR (SELECT count(*) FROM audit.dim_change_audit) <> v_before_changes
        OR (SELECT count(*) FROM staging.stg_fact_sales) <> v_before_stage THEN
        RAISE EXCEPTION 'Rollback did not restore the batch state';
    END IF;

    RAISE NOTICE 'Verified rollback of the sale, price update, staging and audit rows';
END;
$demo$;
ROLLBACK;
