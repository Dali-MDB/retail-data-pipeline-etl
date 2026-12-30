\set ON_ERROR_STOP on

SELECT 'dim_date' AS table_name, count(*) AS row_count FROM dw.dim_date
UNION ALL SELECT 'dim_product', count(*) FROM dw.dim_product
UNION ALL SELECT 'dim_store', count(*) FROM dw.dim_store
UNION ALL SELECT 'fact_sales', count(*) FROM dw.fact_sales;

SELECT business_check, revenue_check, quality_status, count(*)
FROM dw.fact_sales GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

SELECT count(*) - count(DISTINCT sale_id) AS duplicate_sale_ids FROM dw.fact_sales;

SELECT count(*) AS orphan_sales
FROM dw.fact_sales f
LEFT JOIN dw.dim_date d USING (date_key)
LEFT JOIN dw.dim_product p USING (product_key)
LEFT JOIN dw.dim_store s USING (store_key)
WHERE d.date_key IS NULL OR p.product_key IS NULL OR s.store_key IS NULL;

-- Exact: the CHECK constraints of dw.fact_sales make this impossible to break.
SELECT count(*) AS audit_formula_mismatches
FROM dw.fact_sales
WHERE calculated_revenue <> quantity * unit_price * (1 - discount_pct)
   OR revenue_difference <> abs(revenue - calculated_revenue);

SELECT product_key, list_price FROM dw.dim_product WHERE product_key IN (1, 2, 3) ORDER BY product_key;
SELECT batch_name, rejection_reason, count(*) FROM audit.rejected_records GROUP BY 1, 2 ORDER BY 1, 2;
SELECT * FROM audit.batch_reconciliation();
SELECT pipeline_status, publication_status, open_failures, total_dw_sales, published_sales, published_batch_name
FROM analytics.v_pipeline_freshness;
