\set ON_ERROR_STOP on
\pset pager off

-- Chapter 04: PL/pgSQL constructs that the pipeline does not need, shown on a price simulation.
-- The pipeline itself uses set-based SQL, AFTER triggers and procedures without output parameters
-- (see 03_create_audit_tables.sql and 04_functions_and_procedures.sql).
-- Every object is temporary and the transaction is rolled back. Run after Day 1.
BEGIN;

CREATE TEMP TABLE price_proposal (
    product_key integer PRIMARY KEY,
    current_price numeric NOT NULL,
    proposed_price numeric NOT NULL CHECK (proposed_price > 0),
    reason text
);
CREATE TEMP TABLE price_proposal_log (operation text, changed_rows bigint, average_change numeric);

\echo 1. OUT parameters: one call, two results
CREATE FUNCTION pg_temp.price_range(p_category text, OUT lowest numeric, OUT highest numeric)
LANGUAGE sql AS $f$ SELECT min(list_price), max(list_price) FROM dw.dim_product WHERE category = p_category $f$;
SELECT * FROM pg_temp.price_range('Grocery');

\echo 2. INOUT parameter: the procedure receives a price and returns it rounded to .99
CREATE PROCEDURE pg_temp.to_price_point(INOUT p_price numeric)
LANGUAGE plpgsql AS $p$ BEGIN p_price := greatest(ceil(p_price) - 0.01, 0.99); END $p$;
CALL pg_temp.to_price_point(12.30);

\echo 3. BEFORE row trigger: it changes NEW before the row is written
CREATE FUNCTION pg_temp.clean_proposal() RETURNS trigger
LANGUAGE plpgsql AS $t$
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.product_key <> OLD.product_key THEN
        RAISE EXCEPTION 'A proposal cannot move to another product';
    END IF;
    NEW.proposed_price := round(NEW.proposed_price, 2);
    NEW.reason := coalesce(nullif(btrim(NEW.reason), ''), 'not given');
    RETURN NEW;  -- returning NULL would cancel the row
END $t$;
CREATE TRIGGER clean_proposal BEFORE INSERT OR UPDATE ON price_proposal
    FOR EACH ROW EXECUTE FUNCTION pg_temp.clean_proposal();

\echo 4. AFTER statement trigger with a transition table: one log row per statement, whatever its size
CREATE FUNCTION pg_temp.log_proposals() RETURNS trigger
LANGUAGE plpgsql AS $t$
BEGIN
    INSERT INTO price_proposal_log
    SELECT TG_OP, count(*), round(avg(proposed_price - current_price), 2) FROM changed;
    RETURN NULL;
END $t$;
CREATE TRIGGER log_proposals AFTER INSERT ON price_proposal
    REFERENCING NEW TABLE AS changed FOR EACH STATEMENT EXECUTE FUNCTION pg_temp.log_proposals();

INSERT INTO price_proposal
SELECT product_key, list_price, list_price * 1.037, '  ' FROM dw.dim_product WHERE product_key <= 5;
SELECT * FROM price_proposal ORDER BY product_key;
SELECT * FROM price_proposal_log;

\echo 5. INSTEAD OF trigger: a view over a join becomes writable
CREATE TEMP VIEW proposal_by_name AS
SELECT p.product_key, p.product_name, pp.proposed_price FROM price_proposal pp JOIN dw.dim_product p USING (product_key);
CREATE FUNCTION pg_temp.write_proposal() RETURNS trigger
LANGUAGE plpgsql AS $t$
BEGIN
    UPDATE price_proposal SET proposed_price = NEW.proposed_price WHERE product_key = OLD.product_key;
    RETURN NEW;
END $t$;
CREATE TRIGGER write_proposal INSTEAD OF UPDATE ON proposal_by_name
    FOR EACH ROW EXECUTE FUNCTION pg_temp.write_proposal();
UPDATE proposal_by_name SET proposed_price = 9.999 WHERE product_key = 1;
SELECT product_key, proposed_price FROM price_proposal WHERE product_key = 1;

\echo 6. Row variables, loops, CASE and error diagnostics
DO $demo$
DECLARE
    v_product dw.dim_product%ROWTYPE;
    v_price dw.dim_product.list_price%TYPE;
    v_steps integer := 0;
    v_label text;
    v_state text;
    v_constraint text;
    v_row record;
BEGIN
    SELECT * INTO STRICT v_product FROM dw.dim_product WHERE product_key = 1;

    -- WHILE: the number of steps is not known in advance.
    v_price := v_product.list_price;
    WHILE (v_price * 0.95 - v_product.unit_cost) / (v_price * 0.95) >= 0.10 LOOP
        v_price := v_price * 0.95;
        v_steps := v_steps + 1;
    END LOOP;
    v_label := CASE WHEN v_steps = 0 THEN 'no discount possible' WHEN v_steps < 5 THEN 'small room' ELSE 'large room' END;
    RAISE NOTICE 'Product 1: % reductions of 5%% keep a 10%% margin, down to % (%)', v_steps, round(v_price, 2), v_label;

    -- LOOP and EXIT: stop at the first category that reaches the target.
    FOR v_row IN SELECT category, count(*) AS products FROM dw.dim_product GROUP BY category ORDER BY category LOOP
        CONTINUE WHEN v_row.products < 10;
        RAISE NOTICE 'First category with at least 10 products: % (%)', v_row.category, v_row.products;
        EXIT;
    END LOOP;

    BEGIN
        SELECT * INTO STRICT v_product FROM dw.dim_product WHERE product_key = -1;
    EXCEPTION WHEN no_data_found THEN
        RAISE NOTICE 'INTO STRICT: SQLSTATE % when no row matches', SQLSTATE;
    END;

    BEGIN
        UPDATE price_proposal SET proposed_price = 0 WHERE product_key = 2;
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_constraint = CONSTRAINT_NAME;
        RAISE NOTICE 'Refused by % (SQLSTATE %); only this block was undone', v_constraint, v_state;
    END;
END;
$demo$;

\echo 7. The same change written as a loop and as one statement
DO $compare$
DECLARE
    v_row record;
    v_start timestamptz;
    v_loop interval;
BEGIN
    CREATE TEMP TABLE by_loop AS SELECT sale_id, revenue FROM dw.fact_sales;
    CREATE TEMP TABLE by_set AS SELECT sale_id, revenue FROM dw.fact_sales;
    ALTER TABLE by_loop ADD PRIMARY KEY (sale_id);
    v_start := clock_timestamp();
    FOR v_row IN SELECT sale_id FROM by_loop LOOP
        UPDATE by_loop SET revenue = revenue * 1.1 WHERE sale_id = v_row.sale_id;
    END LOOP;
    v_loop := clock_timestamp() - v_start;
    v_start := clock_timestamp();
    UPDATE by_set SET revenue = revenue * 1.1;
    RAISE NOTICE 'Row by row: % ms, one statement: % ms',
        round(extract(epoch FROM v_loop) * 1000), round(extract(epoch FROM clock_timestamp() - v_start) * 1000);
    IF EXISTS (SELECT * FROM by_loop EXCEPT SELECT * FROM by_set) THEN
        RAISE EXCEPTION 'The two versions differ';
    END IF;
END;
$compare$;

ROLLBACK;
