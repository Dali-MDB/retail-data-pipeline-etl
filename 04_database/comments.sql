-- Description of every table, column and routine. psql shows them with \d+ and \df+.
-- The data dictionary is generated from these comments and from the catalogs.

COMMENT ON TABLE dw.dim_date IS 'Calendar, one row per day. Loaded as delivered.';
COMMENT ON COLUMN dw.dim_date.date_key IS 'Day as a number, YYYYMMDD.';
COMMENT ON COLUMN dw.dim_date.date IS 'Calendar day.';
COMMENT ON COLUMN dw.dim_date.year IS 'Calendar year.';
COMMENT ON COLUMN dw.dim_date.quarter IS 'Calendar quarter, 1 to 4.';
COMMENT ON COLUMN dw.dim_date.month IS 'Month number, 1 to 12.';
COMMENT ON COLUMN dw.dim_date.month_name IS 'Month name in English.';
COMMENT ON COLUMN dw.dim_date.week_of_year IS 'Week number given by the source.';
COMMENT ON COLUMN dw.dim_date.day_of_month IS 'Day in the month.';
COMMENT ON COLUMN dw.dim_date.day_of_week IS 'Day number given by the source.';
COMMENT ON COLUMN dw.dim_date.day_name IS 'Day name in English.';
COMMENT ON COLUMN dw.dim_date.is_weekend IS 'True on Saturday and Sunday.';
COMMENT ON COLUMN dw.dim_date.is_holiday IS 'True on a holiday listed by the source.';
COMMENT ON COLUMN dw.dim_date.holiday_name IS 'Name of the holiday, empty on other days.';
COMMENT ON COLUMN dw.dim_date.fiscal_year IS 'Fiscal year given by the source.';
COMMENT ON COLUMN dw.dim_date.fiscal_quarter IS 'Fiscal quarter given by the source.';

COMMENT ON TABLE dw.dim_product IS 'Products, one row per product. A new version replaces the old one (SCD type 1); the old values stay in audit.dim_change_audit.';
COMMENT ON COLUMN dw.dim_product.product_key IS 'Key used by the sales.';
COMMENT ON COLUMN dw.dim_product.product_id IS 'Business number of the product.';
COMMENT ON COLUMN dw.dim_product.product_name IS 'Product name, spaces cleaned.';
COMMENT ON COLUMN dw.dim_product.category IS 'One of Apparel, Electronics, Grocery, Home.';
COMMENT ON COLUMN dw.dim_product.subcategory IS 'Second level of the category.';
COMMENT ON COLUMN dw.dim_product.brand IS 'Brand name.';
COMMENT ON COLUMN dw.dim_product.unit_cost IS 'Current cost of one unit. Used for the profit of all sales, past ones included.';
COMMENT ON COLUMN dw.dim_product.list_price IS 'Current catalogue price. The price of a sale is in dw.fact_sales.';

COMMENT ON TABLE dw.dim_store IS 'Stores, one row per store.';
COMMENT ON COLUMN dw.dim_store.store_key IS 'Key used by the sales.';
COMMENT ON COLUMN dw.dim_store.store_id IS 'Business number of the store.';
COMMENT ON COLUMN dw.dim_store.store_name IS 'Store name.';
COMMENT ON COLUMN dw.dim_store.city IS 'City of the store.';
COMMENT ON COLUMN dw.dim_store.region IS 'One of East, North, South, West.';
COMMENT ON COLUMN dw.dim_store.store_type IS 'Flagship, Standard or Outlet.';
COMMENT ON COLUMN dw.dim_store.opened_on IS 'Opening date. Empty when the source does not give it.';

COMMENT ON TABLE dw.fact_sales IS 'Accepted sales. One row = one product sold on one sale_id. The source has no basket or order number.';
COMMENT ON COLUMN dw.fact_sales.sale_id IS 'Identifier given by the source. Never reused for another sale.';
COMMENT ON COLUMN dw.fact_sales.customer_key IS 'Customer number given by the source. Not checked: the source has no customer file.';
COMMENT ON COLUMN dw.fact_sales.store_key IS 'Store of the sale.';
COMMENT ON COLUMN dw.fact_sales.product_key IS 'Product sold.';
COMMENT ON COLUMN dw.fact_sales.date_key IS 'Day of the sale.';
COMMENT ON COLUMN dw.fact_sales.time_of_day IS 'Time of the sale.';
COMMENT ON COLUMN dw.fact_sales.category IS 'Category written on the sale. Must be the category of the product.';
COMMENT ON COLUMN dw.fact_sales.quantity IS 'Units sold, 1 or more.';
COMMENT ON COLUMN dw.fact_sales.discount_pct IS 'Discount as a share of the price, 0 to 0.30.';
COMMENT ON COLUMN dw.fact_sales.revenue IS 'Amount reported by the source. Never corrected.';
COMMENT ON COLUMN dw.fact_sales.unit_price IS 'Price of one unit before discount.';
COMMENT ON COLUMN dw.fact_sales.calculated_revenue IS 'quantity * unit_price * (1 - discount_pct), not rounded. Always computed by PostgreSQL.';
COMMENT ON COLUMN dw.fact_sales.revenue_difference IS 'Absolute difference between revenue and calculated_revenue.';
COMMENT ON COLUMN dw.fact_sales.business_check IS 'OK for every accepted sale.';
COMMENT ON COLUMN dw.fact_sales.revenue_check IS 'REVIEW when revenue_difference is greater than 0.02, otherwise PASS.';
COMMENT ON COLUMN dw.fact_sales.quality_status IS 'PASS or REVIEW. A REVIEW sale is kept and counted, and must be looked at.';

COMMENT ON TABLE staging.stg_batch IS 'The batch now in staging. One row at most.';
COMMENT ON COLUMN staging.stg_batch.only_row IS 'Always true: allows a single row.';
COMMENT ON COLUMN staging.stg_batch.batch_name IS 'Name of the batch.';
COMMENT ON COLUMN staging.stg_batch.run_token IS 'Identifier of the run that loaded it.';
COMMENT ON COLUMN staging.stg_batch.staged_xact IS 'Transaction that filled staging. Changes each time staging is replaced.';
COMMENT ON COLUMN staging.stg_batch.staged_at IS 'When staging was filled.';
COMMENT ON COLUMN staging.stg_batch.validated_at IS 'When all quality rules passed. Empty before that.';

COMMENT ON TABLE staging.stg_dim_date IS 'Dates of the batch, as written by KNIME.';
COMMENT ON COLUMN staging.stg_dim_date.date_key IS 'Day as a number, YYYYMMDD.';
COMMENT ON COLUMN staging.stg_dim_date.date IS 'Calendar day.';
COMMENT ON COLUMN staging.stg_dim_date.year IS 'Calendar year.';
COMMENT ON COLUMN staging.stg_dim_date.quarter IS 'Calendar quarter, 1 to 4.';
COMMENT ON COLUMN staging.stg_dim_date.month IS 'Month number, 1 to 12.';
COMMENT ON COLUMN staging.stg_dim_date.month_name IS 'Month name in English.';
COMMENT ON COLUMN staging.stg_dim_date.week_of_year IS 'Week number given by the source.';
COMMENT ON COLUMN staging.stg_dim_date.day_of_month IS 'Day in the month.';
COMMENT ON COLUMN staging.stg_dim_date.day_of_week IS 'Day number given by the source.';
COMMENT ON COLUMN staging.stg_dim_date.day_name IS 'Day name in English.';
COMMENT ON COLUMN staging.stg_dim_date.is_weekend IS 'True on Saturday and Sunday.';
COMMENT ON COLUMN staging.stg_dim_date.is_holiday IS 'True on a holiday listed by the source.';
COMMENT ON COLUMN staging.stg_dim_date.holiday_name IS 'Name of the holiday, empty on other days.';
COMMENT ON COLUMN staging.stg_dim_date.fiscal_year IS 'Fiscal year given by the source.';
COMMENT ON COLUMN staging.stg_dim_date.fiscal_quarter IS 'Fiscal quarter given by the source.';
COMMENT ON COLUMN staging.stg_dim_date.datedate_parsed IS 'Date parsed by KNIME. Not loaded.';

COMMENT ON TABLE staging.stg_dim_product IS 'Products of the batch, as written by KNIME.';
COMMENT ON COLUMN staging.stg_dim_product.product_key IS 'Key used by the sales.';
COMMENT ON COLUMN staging.stg_dim_product.product_id IS 'Business number of the product.';
COMMENT ON COLUMN staging.stg_dim_product.product_name IS 'Product name, spaces cleaned.';
COMMENT ON COLUMN staging.stg_dim_product.category IS 'One of Apparel, Electronics, Grocery, Home.';
COMMENT ON COLUMN staging.stg_dim_product.subcategory IS 'Second level of the category.';
COMMENT ON COLUMN staging.stg_dim_product.brand IS 'Brand name.';
COMMENT ON COLUMN staging.stg_dim_product.unit_cost IS 'Current cost of one unit. Used for the profit of all sales, past ones included.';
COMMENT ON COLUMN staging.stg_dim_product.list_price IS 'Current catalogue price. The price of a sale is in dw.fact_sales.';
COMMENT ON COLUMN staging.stg_dim_product.product_name_clean IS 'Name after cleaning by KNIME. Loaded as product_name.';
COMMENT ON COLUMN staging.stg_dim_product.category_clean IS 'Category after cleaning by KNIME. Loaded as category.';
COMMENT ON COLUMN staging.stg_dim_product.subcategory_clean IS 'Subcategory after cleaning by KNIME. Loaded as subcategory.';
COMMENT ON COLUMN staging.stg_dim_product.brand_clean IS 'Brand after cleaning by KNIME. Loaded as brand.';

COMMENT ON TABLE staging.stg_dim_store IS 'Stores of the batch, as written by KNIME.';
COMMENT ON COLUMN staging.stg_dim_store.store_key IS 'Key used by the sales.';
COMMENT ON COLUMN staging.stg_dim_store.store_id IS 'Business number of the store.';
COMMENT ON COLUMN staging.stg_dim_store.store_name IS 'Store name.';
COMMENT ON COLUMN staging.stg_dim_store.city IS 'City of the store.';
COMMENT ON COLUMN staging.stg_dim_store.region IS 'One of East, North, South, West.';
COMMENT ON COLUMN staging.stg_dim_store.store_type IS 'Flagship, Standard or Outlet.';
COMMENT ON COLUMN staging.stg_dim_store.opened_on IS 'Opening date. Empty when the source does not give it.';
COMMENT ON COLUMN staging.stg_dim_store.store_name_clean IS 'Name after cleaning by KNIME. Loaded as store_name.';
COMMENT ON COLUMN staging.stg_dim_store.city_clean IS 'City after cleaning by KNIME. Loaded as city.';
COMMENT ON COLUMN staging.stg_dim_store.region_clean IS 'Region after cleaning by KNIME. Loaded as region.';
COMMENT ON COLUMN staging.stg_dim_store.store_type_clean IS 'Store type after cleaning by KNIME. Loaded as store_type.';

COMMENT ON TABLE staging.stg_fact_sales IS 'Sales of the batch, accepted and rejected by KNIME. Text columns, so that a bad value rejects its row and not the batch.';
COMMENT ON COLUMN staging.stg_fact_sales.staging_row IS 'Order of the row in staging.';
COMMENT ON COLUMN staging.stg_fact_sales.knime_row_id IS 'Row identifier written by KNIME.';
COMMENT ON COLUMN staging.stg_fact_sales.source_row IS 'Line of the row in the raw file, header not counted.';
COMMENT ON COLUMN staging.stg_fact_sales.sale_id IS 'As written by KNIME. Identifier given by the source. Never reused for another sale.';
COMMENT ON COLUMN staging.stg_fact_sales.customer_key IS 'As written by KNIME. Customer number given by the source. Not checked: the source has no customer file.';
COMMENT ON COLUMN staging.stg_fact_sales.store_key IS 'As written by KNIME. Store of the sale.';
COMMENT ON COLUMN staging.stg_fact_sales.product_key IS 'As written by KNIME. Product sold.';
COMMENT ON COLUMN staging.stg_fact_sales.date_key IS 'As written by KNIME. Day of the sale.';
COMMENT ON COLUMN staging.stg_fact_sales.time_of_day IS 'As written by KNIME. Time of the sale.';
COMMENT ON COLUMN staging.stg_fact_sales.category IS 'As written by KNIME. Category written on the sale. Must be the category of the product.';
COMMENT ON COLUMN staging.stg_fact_sales.discount_pct IS 'As written by KNIME. Discount as a share of the price, 0 to 0.30.';
COMMENT ON COLUMN staging.stg_fact_sales.revenue IS 'As written by KNIME. Amount reported by the source. Never corrected.';
COMMENT ON COLUMN staging.stg_fact_sales.unit_price IS 'As written by KNIME. Price of one unit before discount.';
COMMENT ON COLUMN staging.stg_fact_sales.quantity IS 'As written by KNIME. Units sold, 1 or more.';
COMMENT ON COLUMN staging.stg_fact_sales.time_of_day_parsed IS 'Time parsed by KNIME.';
COMMENT ON COLUMN staging.stg_fact_sales.business_check IS 'As written by KNIME. OK for every accepted sale.';
COMMENT ON COLUMN staging.stg_fact_sales.calculated_revenue IS 'Computed by KNIME, rounded to 6 decimals. Provisional: the load ignores it and computes the amount again.';
COMMENT ON COLUMN staging.stg_fact_sales.revenue_difference IS 'Computed by KNIME. Provisional, not used by the load.';
COMMENT ON COLUMN staging.stg_fact_sales.revenue_check IS 'Computed by KNIME: REVIEW when the difference is greater than 0.02, otherwise OK. Provisional, not used by the load.';
COMMENT ON COLUMN staging.stg_fact_sales.quality_status IS 'PASS, REVIEW or REJECT. Set by KNIME; the quality gate changes a faulty row to REJECT. The load decides between PASS and REVIEW again.';

COMMENT ON TABLE staging.stg_raw_sales IS 'Lines of the raw sales file, before KNIME.';
COMMENT ON COLUMN staging.stg_raw_sales.source_row IS 'Line in the raw file, header not counted.';
COMMENT ON COLUMN staging.stg_raw_sales.raw_values IS 'Values of the line, as delivered.';

COMMENT ON TABLE audit.etl_run_log IS 'One row per load of the warehouse, replays included.';
COMMENT ON COLUMN audit.etl_run_log.run_id IS 'Number of the load.';
COMMENT ON COLUMN audit.etl_run_log.batch_name IS 'Name of the batch.';
COMMENT ON COLUMN audit.etl_run_log.run_token IS 'Identifier of the run.';
COMMENT ON COLUMN audit.etl_run_log.load_mode IS 'initial, incremental, or replay when the same content was already loaded.';
COMMENT ON COLUMN audit.etl_run_log.input_fingerprint IS 'SHA-256 of the staged content. Tells a replay from a changed batch.';
COMMENT ON COLUMN audit.etl_run_log.loaded_at IS 'When the load was committed.';
COMMENT ON COLUMN audit.etl_run_log.date_rows_applied IS 'Dates inserted or changed.';
COMMENT ON COLUMN audit.etl_run_log.product_rows_applied IS 'Products inserted or changed.';
COMMENT ON COLUMN audit.etl_run_log.store_rows_applied IS 'Stores inserted or changed.';
COMMENT ON COLUMN audit.etl_run_log.staged_rows IS 'Sales delivered. Equals accepted_rows + rejected_rows.';
COMMENT ON COLUMN audit.etl_run_log.accepted_rows IS 'Sales accepted. Equals sales_inserted + sales_updated + sales_unchanged.';
COMMENT ON COLUMN audit.etl_run_log.review_rows IS 'Accepted sales with the status REVIEW.';
COMMENT ON COLUMN audit.etl_run_log.reclassified_rows IS 'Sales whose KNIME status was changed by the exact computation.';
COMMENT ON COLUMN audit.etl_run_log.rejected_rows IS 'Sales rejected.';
COMMENT ON COLUMN audit.etl_run_log.sales_inserted IS 'New sales.';
COMMENT ON COLUMN audit.etl_run_log.sales_updated IS 'Existing sales corrected.';
COMMENT ON COLUMN audit.etl_run_log.sales_unchanged IS 'Sales already loaded with the same values.';
COMMENT ON COLUMN audit.etl_run_log.quarantine_inserted IS 'New rows in audit.rejected_records. 0 on a replay.';
COMMENT ON COLUMN audit.etl_run_log.attempted_by IS 'Database user.';

COMMENT ON TABLE audit.rejected_records IS 'Quarantine: one row per rejected line of a batch.';
COMMENT ON COLUMN audit.rejected_records.rejection_id IS 'Number of the rejection.';
COMMENT ON COLUMN audit.rejected_records.batch_name IS 'Name of the batch.';
COMMENT ON COLUMN audit.rejected_records.source_row IS 'Line in the raw file. With batch_name, identifies the rejection.';
COMMENT ON COLUMN audit.rejected_records.sale_id IS 'Sale number as delivered.';
COMMENT ON COLUMN audit.rejected_records.rejection_reason IS 'First rule broken.';
COMMENT ON COLUMN audit.rejected_records.payload IS 'Row as written by KNIME.';
COMMENT ON COLUMN audit.rejected_records.raw_payload IS 'Line of the raw file. Empty when the raw file was not given.';
COMMENT ON COLUMN audit.rejected_records.quarantined_at IS 'When the row was rejected.';

COMMENT ON TABLE audit.failed_loads IS 'One row per failed try of a task.';
COMMENT ON COLUMN audit.failed_loads.failure_id IS 'Number of the failure.';
COMMENT ON COLUMN audit.failed_loads.batch_name IS 'Name of the batch.';
COMMENT ON COLUMN audit.failed_loads.run_token IS 'Identifier of the run.';
COMMENT ON COLUMN audit.failed_loads.task_id IS 'Task that failed.';
COMMENT ON COLUMN audit.failed_loads.try_number IS 'Number of the try.';
COMMENT ON COLUMN audit.failed_loads.error_category IS 'DATABASE, DATA_CONTRACT, DATA_QUALITY, FILE, KNIME, TASK_KILLED or OTHER.';
COMMENT ON COLUMN audit.failed_loads.exception_type IS 'Python class of the error. The message is not kept: it may hold data.';
COMMENT ON COLUMN audit.failed_loads.sqlstate IS 'PostgreSQL error code, when the error comes from PostgreSQL.';
COMMENT ON COLUMN audit.failed_loads.final_failure IS 'True when no retry was left.';
COMMENT ON COLUMN audit.failed_loads.attempted_by IS 'Database user.';
COMMENT ON COLUMN audit.failed_loads.failed_at IS 'When the try failed.';
COMMENT ON COLUMN audit.failed_loads.resolved_at IS 'When the failure was closed. Empty while it is open.';
COMMENT ON COLUMN audit.failed_loads.resolution_note IS 'How it was closed.';

COMMENT ON TABLE audit.dq_checks_log IS 'One row per quality rule and per run.';
COMMENT ON COLUMN audit.dq_checks_log.check_id IS 'Number of the check.';
COMMENT ON COLUMN audit.dq_checks_log.batch_name IS 'Name of the batch.';
COMMENT ON COLUMN audit.dq_checks_log.run_token IS 'Identifier of the run.';
COMMENT ON COLUMN audit.dq_checks_log.check_name IS 'Name of the rule.';
COMMENT ON COLUMN audit.dq_checks_log.table_name IS 'Table checked.';
COMMENT ON COLUMN audit.dq_checks_log.status IS 'PASS or FAIL.';
COMMENT ON COLUMN audit.dq_checks_log.failed_rows IS 'Rows that break the rule.';
COMMENT ON COLUMN audit.dq_checks_log.details IS 'What was checked.';
COMMENT ON COLUMN audit.dq_checks_log.checked_at IS 'When it was checked.';

COMMENT ON TABLE audit.dim_change_audit IS 'Old and new values of each changed product. Written by a trigger.';
COMMENT ON COLUMN audit.dim_change_audit.change_id IS 'Number of the change.';
COMMENT ON COLUMN audit.dim_change_audit.batch_name IS 'Batch that made the change.';
COMMENT ON COLUMN audit.dim_change_audit.product_key IS 'Product changed.';
COMMENT ON COLUMN audit.dim_change_audit.old_values IS 'Values before.';
COMMENT ON COLUMN audit.dim_change_audit.new_values IS 'Values after.';
COMMENT ON COLUMN audit.dim_change_audit.changed_at IS 'When it changed.';
COMMENT ON COLUMN audit.dim_change_audit.changed_by IS 'Database user.';

COMMENT ON TABLE audit.fact_change_audit IS 'Old and new values of each corrected or deleted sale. Written by a trigger.';
COMMENT ON COLUMN audit.fact_change_audit.change_id IS 'Number of the change.';
COMMENT ON COLUMN audit.fact_change_audit.batch_name IS 'Batch that made the change.';
COMMENT ON COLUMN audit.fact_change_audit.operation IS 'UPDATE or DELETE.';
COMMENT ON COLUMN audit.fact_change_audit.sale_id IS 'Sale changed.';
COMMENT ON COLUMN audit.fact_change_audit.old_values IS 'Values before.';
COMMENT ON COLUMN audit.fact_change_audit.new_values IS 'Values after. Empty for a deletion.';
COMMENT ON COLUMN audit.fact_change_audit.changed_at IS 'When it changed.';
COMMENT ON COLUMN audit.fact_change_audit.changed_by IS 'Database user.';

COMMENT ON TABLE audit.dashboard_refresh_log IS 'One row per successful refresh of the four materialized views.';
COMMENT ON COLUMN audit.dashboard_refresh_log.refresh_id IS 'Number of the refresh.';
COMMENT ON COLUMN audit.dashboard_refresh_log.etl_run_id IS 'Last load of the warehouse at that time.';
COMMENT ON COLUMN audit.dashboard_refresh_log.run_token IS 'Identifier of the run.';
COMMENT ON COLUMN audit.dashboard_refresh_log.fact_rows IS 'Sales in the warehouse at that time.';
COMMENT ON COLUMN audit.dashboard_refresh_log.total_revenue IS 'Revenue in the warehouse at that time.';
COMMENT ON COLUMN audit.dashboard_refresh_log.started_at IS 'When the refresh began.';
COMMENT ON COLUMN audit.dashboard_refresh_log.refreshed_at IS 'When it was committed.';
COMMENT ON COLUMN audit.dashboard_refresh_log.refreshed_by IS 'Database user.';

COMMENT ON TABLE audit.store_manager_store IS 'Stores that each store manager may read. Used by the row-level security policy.';
COMMENT ON COLUMN audit.store_manager_store.manager_role IS 'Database role of the manager.';
COMMENT ON COLUMN audit.store_manager_store.store_key IS 'Store the manager may read.';

COMMENT ON MATERIALIZED VIEW analytics.mv_monthly_summary IS 'Sales per calendar month, with growth, 3-month average and total since January.';

COMMENT ON MATERIALIZED VIEW analytics.mv_pareto_products IS 'Products ranked by revenue, with their class: A up to and including the product that crosses 80%, B up to 95%, C the rest.';

COMMENT ON MATERIALIZED VIEW analytics.mv_product_health_score IS 'Score of each product: 45% revenue rank, 35% margin rank, 20% share of sales without a revenue alert.';

COMMENT ON MATERIALIZED VIEW analytics.mv_store_health_score IS 'Score of each store: 50% revenue rank, 30% average sale rank, 20% share of sales without a revenue alert.';

COMMENT ON VIEW analytics.v_data_quality_summary IS 'Result of each batch at its last load.';

COMMENT ON VIEW analytics.v_pipeline_freshness IS 'State of the warehouse and of the published views, in one row.';

COMMENT ON VIEW analytics.v_rejected_records_detail IS 'Quarantine with one column per value.';

COMMENT ON VIEW audit.superseded_sales IS 'Previous versions of the corrected sales, read from audit.fact_change_audit. Used to refuse late files.';

COMMENT ON FUNCTION dw.calculate_revenue(integer, numeric, numeric) IS 'Revenue expected from quantity, price and discount, in exact decimal arithmetic.';
COMMENT ON FUNCTION dw.revenue_check(numeric) IS 'PASS up to a difference of 0.02 included, REVIEW above.';
COMMENT ON PROCEDURE dw.load_staged_batch(text, boolean, text, boolean) IS 'Loads the validated batch into the warehouse in one transaction.';
COMMENT ON FUNCTION staging.safe_bigint(text) IS 'Text to bigint, or NULL when it is not a whole number.';
COMMENT ON FUNCTION staging.safe_integer(text) IS 'Text to integer, or NULL when it is not a whole number.';
COMMENT ON FUNCTION staging.safe_numeric(text) IS 'Text to numeric, or NULL when it is not a finite number.';
COMMENT ON FUNCTION staging.safe_time(text) IS 'Text to time, or NULL when it is not a valid time.';
COMMENT ON FUNCTION staging.claim_batch(text, text) IS 'Checks that staging still holds the batch of this run, and locks it.';
COMMENT ON FUNCTION staging.profile_table(text) IS 'Rows, missing values and distinct values of each column of a staging table.';
COMMENT ON FUNCTION staging.apply_sql_rules(boolean) IS 'Computes the amounts again and gives each staged sale its final status.';
COMMENT ON FUNCTION audit.batch_reconciliation(text) IS 'Compares the rows delivered, accepted and rejected of one batch.';
COMMENT ON FUNCTION audit.record_failed_load(text, text, text, integer, text, text, text, boolean) IS 'Writes a failed try in audit.failed_loads.';
COMMENT ON FUNCTION audit.resolve_failure(bigint, text) IS 'Closes a failure by hand, with a note.';
COMMENT ON FUNCTION audit.can_read_store(integer) IS 'True when the current user may read a store. Used by the row-level security policy.';
COMMENT ON FUNCTION audit.log_product_update() IS 'Trigger: records a changed product.';
COMMENT ON FUNCTION audit.log_sale_change() IS 'Trigger: records a corrected or deleted sale.';
COMMENT ON FUNCTION audit.forbid_truncate() IS 'Trigger: refuses TRUNCATE on an audited table.';
COMMENT ON PROCEDURE analytics.refresh_dashboard(text) IS 'Refreshes the four materialized views in one transaction and records it.';
