\set ON_ERROR_STOP on
\pset pager off

-- Run as the warehouse owner after loading the sample data.
ANALYZE dw.fact_sales;
ANALYZE dw.dim_product;

\echo Before: computed predicate on the date key
EXPLAIN (ANALYZE, BUFFERS)
SELECT p.category, count(*) AS sales_count, sum(f.revenue) AS revenue
FROM dw.fact_sales f JOIN dw.dim_product p USING (product_key)
WHERE f.date_key + 0 = 20250115
GROUP BY p.category ORDER BY p.category;

\echo After: direct equality predicate on the indexed date key
EXPLAIN (ANALYZE, BUFFERS)
SELECT p.category, count(*) AS sales_count, sum(f.revenue) AS revenue
FROM dw.fact_sales f JOIN dw.dim_product p USING (product_key)
WHERE f.date_key = 20250115
GROUP BY p.category ORDER BY p.category;

WITH before AS (
    SELECT p.category, count(*) AS sales_count, sum(f.revenue) AS revenue
    FROM dw.fact_sales f JOIN dw.dim_product p USING (product_key)
    WHERE f.date_key + 0 = 20250115
    GROUP BY p.category
), after AS (
    SELECT p.category, count(*) AS sales_count, sum(f.revenue) AS revenue
    FROM dw.fact_sales f JOIN dw.dim_product p USING (product_key)
    WHERE f.date_key = 20250115
    GROUP BY p.category
)
SELECT count(*) AS result_rows,
    (SELECT sum(sales_count) FROM after) AS matched_sales,
    NOT EXISTS ((SELECT * FROM before EXCEPT SELECT * FROM after)
        UNION ALL (SELECT * FROM after EXCEPT SELECT * FROM before)) AS same_result
FROM after;
