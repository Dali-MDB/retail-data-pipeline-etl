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

-- Preserve KNIME's classification near the threshold and allow floating-point noise here.
SELECT count(*) AS audit_formula_mismatches
FROM dw.fact_sales
WHERE abs(calculated_revenue - quantity * unit_price * (1 - discount_pct)) > 0.000000001
   OR abs(revenue_difference - abs(revenue - calculated_revenue)) > 0.000000001;

SELECT product_key, list_price FROM dw.dim_product WHERE product_key IN (1, 2, 3) ORDER BY product_key;
SELECT batch_name, rejection_reason, count(*) FROM audit.rejected_records GROUP BY 1, 2 ORDER BY 1, 2;
SELECT batch_name, load_mode, accepted_rows, review_rows, sales_inserted,
    product_rows_applied, rejected_rows, quarantine_inserted
FROM audit.etl_run_log ORDER BY run_id;
