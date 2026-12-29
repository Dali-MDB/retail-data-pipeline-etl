\set ON_ERROR_STOP on
\pset pager off

-- Chapter 03: the ways to keep an intermediate result, on the real tables, and when to choose each.
-- Run after Day 1 and one refresh. Everything happens in one transaction and is rolled back.
--
--   subquery            used once, short
--   CTE                 used in one statement; names each step; PostgreSQL inlines it when used once
--   temporary table     used by several statements of one session; can be indexed and analyzed
--   view                a definition reused everywhere, always current, computed at each read
--   materialized view   an expensive result read often, that may be as old as its last refresh
BEGIN;

\echo A. Subqueries: scalar (overall average) and correlated (average of the same category)
SELECT p.product_key, p.category, p.list_price,
    (SELECT round(avg(list_price), 2) FROM dw.dim_product) AS overall_avg
FROM dw.dim_product p
WHERE p.list_price > 3 * (SELECT avg(c.list_price) FROM dw.dim_product c WHERE c.category = p.category)
ORDER BY p.list_price DESC, p.product_key LIMIT 5;

\echo B. Chained CTEs: each step is filtered, projected and aggregated before the next one
WITH january AS (              -- early filter and early projection
    SELECT f.product_key, f.revenue
    FROM dw.fact_sales f JOIN dw.dim_date d USING (date_key)
    WHERE d.year = 2025 AND d.month = 1
), by_product AS (             -- early aggregation: at most 400 rows reach the join
    SELECT product_key, count(*) AS sales, sum(revenue) AS revenue FROM january GROUP BY product_key
), by_category AS (
    SELECT p.category, sum(b.sales) AS sales, sum(b.revenue) AS revenue
    FROM by_product b JOIN dw.dim_product p USING (product_key) GROUP BY p.category
)
SELECT category, sales, revenue, round(100 * revenue / sum(revenue) OVER (), 2) AS revenue_pct
FROM by_category ORDER BY revenue DESC;

\echo C. Debugging the same chain: count the rows of each step, and prove that the join lost none
WITH january AS (
    SELECT f.product_key, f.revenue
    FROM dw.fact_sales f JOIN dw.dim_date d USING (date_key)
    WHERE d.year = 2025 AND d.month = 1
), by_product AS (
    SELECT product_key, count(*) AS sales, sum(revenue) AS revenue FROM january GROUP BY product_key
), joined AS (
    SELECT b.*, p.category FROM by_product b LEFT JOIN dw.dim_product p USING (product_key)
)
SELECT (SELECT count(*) FROM january) AS filtered_sales,
    (SELECT sum(sales) FROM by_product) AS sales_after_group,
    (SELECT count(*) FROM by_product) AS products,
    (SELECT count(*) FROM joined) AS products_after_join,
    (SELECT count(*) FROM joined WHERE category IS NULL) AS products_without_match;

\echo D. CTE inlined (NOT MATERIALIZED): the filter reaches the index
EXPLAIN (ANALYZE, COSTS OFF)
WITH s AS NOT MATERIALIZED (SELECT * FROM dw.fact_sales)
SELECT count(*), sum(revenue) FROM s WHERE date_key = 20250115;

\echo E. CTE MATERIALIZED: the whole table is read and stored before the filter
EXPLAIN (ANALYZE, COSTS OFF)
WITH s AS MATERIALIZED (SELECT * FROM dw.fact_sales)
SELECT count(*), sum(revenue) FROM s WHERE date_key = 20250115;

\echo F. CTE used twice: PostgreSQL materializes it once, which is the right choice here
EXPLAIN (ANALYZE, COSTS OFF)
WITH store_revenue AS (SELECT store_key, sum(revenue) AS revenue FROM dw.fact_sales GROUP BY store_key)
SELECT count(*) FROM store_revenue WHERE revenue > (SELECT avg(revenue) FROM store_revenue);

\echo G. View and materialized view: same rows, different work at read time
CREATE TEMP VIEW live_monthly_revenue AS
SELECT d.year, d.month, round(sum(f.revenue), 2) AS revenue
FROM dw.fact_sales f JOIN dw.dim_date d USING (date_key) GROUP BY d.year, d.month;
EXPLAIN (ANALYZE, COSTS OFF) SELECT * FROM live_monthly_revenue WHERE year = 2025;
EXPLAIN (ANALYZE, COSTS OFF) SELECT year, month, total_revenue FROM analytics.mv_monthly_summary WHERE year = 2025;

\echo H. Temporary table with an explicit structure, an index and statistics
CREATE TEMP TABLE daily_store_sales (
    date_key integer NOT NULL,
    store_key integer NOT NULL,
    orders bigint NOT NULL,
    revenue numeric NOT NULL,
    PRIMARY KEY (date_key, store_key)
) ON COMMIT DROP;
\timing on
INSERT INTO daily_store_sales
SELECT date_key, store_key, count(*), sum(revenue) FROM dw.fact_sales GROUP BY date_key, store_key;
CREATE INDEX daily_store_sales_store_idx ON daily_store_sales (store_key);
ANALYZE daily_store_sales;
\timing off
-- The three times above are the price of the table. It pays only if several statements reuse it:
EXPLAIN (ANALYZE, COSTS OFF) SELECT sum(revenue) FROM daily_store_sales WHERE store_key = 7;
EXPLAIN (ANALYZE, COSTS OFF) SELECT max(orders) FROM daily_store_sales WHERE date_key = 20250115;

\echo I. CREATE TEMP TABLE AS: shorter, but without keys or constraints
CREATE TEMP TABLE top_products ON COMMIT DROP AS
SELECT product_key, sum(revenue) AS revenue FROM dw.fact_sales GROUP BY product_key ORDER BY revenue DESC LIMIT 10;
SELECT count(*) AS rows_kept, min(revenue) AS smallest FROM top_products;

\echo J. Recursive CTE: days missing from dim_date, and days without a sale, in the loaded period
-- The anchor returns no row when nothing is loaded, so the recursion stops at once instead of looping on NULL.
WITH RECURSIVE period AS (
    SELECT min(d.date) AS first_day, max(d.date) AS last_day
    FROM dw.fact_sales f JOIN dw.dim_date d USING (date_key)
), calendar AS (
    SELECT first_day AS day, last_day FROM period WHERE first_day IS NOT NULL
    UNION ALL
    SELECT day + 1, last_day FROM calendar WHERE day < last_day
)
SELECT count(*) AS days_checked,
    count(*) FILTER (WHERE d.date_key IS NULL) AS days_missing_from_dim_date,
    count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM dw.fact_sales f WHERE f.date_key = d.date_key))
        AS days_without_sales
FROM calendar c LEFT JOIN dw.dim_date d ON d.date = c.day;

\echo K. All the forms above give the same revenue
DO $check$
DECLARE
    v_revenue numeric[];
BEGIN
    SELECT ARRAY[(SELECT sum(revenue) FROM dw.fact_sales), (SELECT sum(revenue) FROM live_monthly_revenue),
        (SELECT sum(revenue) FROM daily_store_sales), (SELECT sum(total_revenue) FROM analytics.mv_monthly_summary)]
        INTO v_revenue;
    IF (SELECT count(DISTINCT x) FROM unnest(v_revenue) x) <> 1 THEN
        RAISE EXCEPTION 'Different totals: %. Refresh the materialized views, then run again.', v_revenue;
    END IF;
    RAISE NOTICE 'Table, view, temporary table and materialized view agree on %', v_revenue[1];
END;
$check$;

ROLLBACK;
