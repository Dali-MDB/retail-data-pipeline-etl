\set ON_ERROR_STOP on
\pset pager off

-- Chapter 03: read execution plans and compare two forms of the same question.
-- Run as the warehouse owner after Day 1. It creates temporary objects only and changes no warehouse row.
-- Times depend on the machine, the cache and the data: compare plans and buffers first.

-- Run a query several times and return the median planning and execution times.
CREATE FUNCTION pg_temp.measure(p_query text, p_runs integer DEFAULT 7,
    OUT planning_ms numeric, OUT execution_ms numeric, OUT buffers bigint)
LANGUAGE plpgsql AS $function$
DECLARE
    v_plan json;
    v_planning numeric[];
    v_execution numeric[];
BEGIN
    FOR i IN 1..p_runs LOOP
        EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || p_query INTO v_plan;
        v_planning := v_planning || (v_plan -> 0 ->> 'Planning Time')::numeric;
        v_execution := v_execution || (v_plan -> 0 ->> 'Execution Time')::numeric;
    END LOOP;
    SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY x) INTO planning_ms FROM unnest(v_planning) x;
    SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY x) INTO execution_ms FROM unnest(v_execution) x;
    buffers := (v_plan -> 0 -> 'Plan' ->> 'Shared Hit Blocks')::bigint
             + (v_plan -> 0 -> 'Plan' ->> 'Shared Read Blocks')::bigint;
END;
$function$;

ANALYZE dw.fact_sales;
ANALYZE dw.dim_product;

\echo 1. Non-sargable: the column is inside an expression, so the index on date_key cannot be used
EXPLAIN (ANALYZE, BUFFERS)
SELECT p.category, count(*) AS sales, sum(f.revenue) AS revenue
FROM dw.fact_sales f JOIN dw.dim_product p USING (product_key)
WHERE f.date_key + 0 = 20250115
GROUP BY p.category;

\echo 2. Sargable: the same condition written directly on the indexed column
EXPLAIN (ANALYZE, BUFFERS)
SELECT p.category, count(*) AS sales, sum(f.revenue) AS revenue
FROM dw.fact_sales f JOIN dw.dim_product p USING (product_key)
WHERE f.date_key = 20250115
GROUP BY p.category;

\echo 3. An index is not always useful: this predicate keeps most of the table, so PostgreSQL reads it all
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*), sum(revenue) FROM dw.fact_sales WHERE date_key >= 20240201;

-- Rows: "rows=" in the first parenthesis is the estimate, in the second the reality. In plan 1 the planner
-- has no statistics for date_key + 0 and assumes 0.5% of the table; in plan 2 it knows the column.

\echo 4. Median of seven runs on the same data
CREATE TEMP TABLE compared (label text PRIMARY KEY, query text NOT NULL);
INSERT INTO compared VALUES
('1 non-sargable', $q$SELECT p.category, count(*) AS sales, sum(f.revenue) AS revenue
    FROM dw.fact_sales f JOIN dw.dim_product p USING (product_key)
    WHERE f.date_key + 0 = 20250115 GROUP BY p.category$q$),
('2 sargable', $q$SELECT p.category, count(*) AS sales, sum(f.revenue) AS revenue
    FROM dw.fact_sales f JOIN dw.dim_product p USING (product_key)
    WHERE f.date_key = 20250115 GROUP BY p.category$q$);
SELECT c.label, round(m.planning_ms, 2) AS planning_ms, round(m.execution_ms, 2) AS execution_ms, m.buffers
FROM compared c CROSS JOIN LATERAL pg_temp.measure(c.query) m ORDER BY c.label;

\echo 5. A faster query is only an optimisation if it returns the same rows
DO $check$
DECLARE
    v_before text;
    v_after text;
    v_different bigint;
BEGIN
    SELECT query INTO STRICT v_before FROM compared WHERE label = '1 non-sargable';
    SELECT query INTO STRICT v_after FROM compared WHERE label = '2 sargable';
    EXECUTE format('SELECT count(*) FROM ((%1$s EXCEPT ALL %2$s) UNION ALL (%2$s EXCEPT ALL %1$s)) d',
        '(' || v_before || ')', '(' || v_after || ')') INTO v_different;
    IF v_different <> 0 THEN
        RAISE EXCEPTION 'The two queries differ by % rows', v_different;
    END IF;
    RAISE NOTICE 'Same result verified';
END;
$check$;

DROP TABLE compared;
