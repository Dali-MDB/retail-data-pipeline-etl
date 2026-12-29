-- Needs the group roles of 00_create_roles.sql and every object of scripts 00 to 05.
BEGIN;

REVOKE ALL ON SCHEMA staging, dw, audit, analytics FROM PUBLIC;

CREATE TABLE IF NOT EXISTS audit.store_manager_store (
    manager_role name NOT NULL,
    store_key integer NOT NULL REFERENCES dw.dim_store(store_key) ON DELETE CASCADE,
    PRIMARY KEY (manager_role, store_key)
);

CREATE OR REPLACE FUNCTION audit.can_read_store(p_store_key integer) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO pg_catalog, pg_temp
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM audit.store_manager_store
        WHERE manager_role = session_user AND store_key = p_store_key
    );
$function$;

REVOKE EXECUTE ON FUNCTION audit.can_read_store(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION audit.can_read_store(integer) TO store_manager;

-- etl_service fills staging and calls procedures. It cannot write to dw or audit tables directly,
-- except the quality log.
GRANT USAGE ON SCHEMA staging, dw, audit, analytics TO etl_service;
GRANT SELECT, INSERT, TRUNCATE ON staging.stg_dim_date, staging.stg_dim_product, staging.stg_dim_store,
    staging.stg_fact_sales, staging.stg_raw_sales, staging.stg_batch TO etl_service;
GRANT UPDATE (quality_status, business_check) ON staging.stg_fact_sales TO etl_service;
GRANT UPDATE (validated_at) ON staging.stg_batch TO etl_service;
GRANT SELECT ON dw.dim_date, dw.dim_product, dw.dim_store, dw.fact_sales TO etl_service;
GRANT SELECT, INSERT ON audit.dq_checks_log TO etl_service;
GRANT SELECT ON audit.superseded_sales TO etl_service;
GRANT EXECUTE ON FUNCTION staging.safe_numeric(text), staging.safe_bigint(text), staging.safe_integer(text),
    staging.safe_time(text), staging.claim_batch(text, text), staging.profile_table(text),
    staging.apply_sql_rules(boolean) TO etl_service;
GRANT EXECUTE ON PROCEDURE dw.load_staged_batch(text, boolean, text, boolean) TO etl_service;
GRANT EXECUTE ON PROCEDURE analytics.refresh_dashboard(text) TO etl_service;
GRANT EXECUTE ON FUNCTION audit.batch_reconciliation(text) TO etl_service, auditor;
GRANT EXECUTE ON FUNCTION audit.record_failed_load(text, text, text, integer, text, text, text, boolean)
    TO etl_service;
GRANT SELECT (run_id, batch_name, run_token, load_mode, date_rows_applied, product_rows_applied,
    store_rows_applied, staged_rows, accepted_rows, review_rows, reclassified_rows, rejected_rows,
    sales_inserted, sales_updated, sales_unchanged, quarantine_inserted, loaded_at)
    ON audit.etl_run_log TO etl_service;

GRANT USAGE ON SCHEMA dw TO bi_analyst, store_manager;
GRANT USAGE ON SCHEMA audit TO store_manager, auditor;
GRANT SELECT ON dw.dim_date, dw.dim_product, dw.dim_store, dw.fact_sales
    TO bi_analyst, store_manager;
GRANT SELECT ON audit.etl_run_log, audit.failed_loads, audit.rejected_records, audit.dim_change_audit,
    audit.fact_change_audit, audit.dq_checks_log, audit.dashboard_refresh_log TO auditor;

-- The dashboard reads these views and nothing in audit directly.
GRANT USAGE ON SCHEMA analytics TO bi_analyst, auditor;
GRANT SELECT ON analytics.mv_monthly_summary, analytics.mv_pareto_products,
    analytics.mv_product_health_score, analytics.mv_store_health_score TO bi_analyst;
GRANT SELECT ON analytics.v_data_quality_summary, analytics.v_pipeline_freshness,
    analytics.v_rejected_records_detail TO bi_analyst, auditor, etl_service;

ALTER TABLE dw.dim_store ENABLE ROW LEVEL SECURITY;
ALTER TABLE dw.fact_sales ENABLE ROW LEVEL SECURITY;

-- The table owner (the installer) is not limited by these policies.
-- The DQ checks compare staged keys with the warehouse, so the ETL role reads every store.
DROP POLICY IF EXISTS etl_reads_all_stores ON dw.dim_store;
CREATE POLICY etl_reads_all_stores ON dw.dim_store FOR SELECT TO etl_service USING (true);
DROP POLICY IF EXISTS etl_reads_all_sales ON dw.fact_sales;
CREATE POLICY etl_reads_all_sales ON dw.fact_sales FOR SELECT TO etl_service USING (true);

DROP POLICY IF EXISTS analyst_reads_all_stores ON dw.dim_store;
CREATE POLICY analyst_reads_all_stores ON dw.dim_store FOR SELECT TO bi_analyst USING (true);
DROP POLICY IF EXISTS analyst_reads_all_sales ON dw.fact_sales;
CREATE POLICY analyst_reads_all_sales ON dw.fact_sales FOR SELECT TO bi_analyst USING (true);

DROP POLICY IF EXISTS manager_reads_assigned_stores ON dw.dim_store;
CREATE POLICY manager_reads_assigned_stores ON dw.dim_store FOR SELECT TO store_manager
    USING (audit.can_read_store(store_key));
DROP POLICY IF EXISTS manager_reads_assigned_sales ON dw.fact_sales;
CREATE POLICY manager_reads_assigned_sales ON dw.fact_sales FOR SELECT TO store_manager
    USING (audit.can_read_store(store_key));

COMMIT;
