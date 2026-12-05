BEGIN;

DO $roles$
DECLARE
    group_name text;
BEGIN
    FOREACH group_name IN ARRAY ARRAY['etl_service', 'bi_analyst', 'store_manager', 'auditor'] LOOP
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = group_name
            AND (rolcanlogin OR rolsuper OR rolbypassrls)) THEN
            RAISE EXCEPTION '% must be a NOLOGIN group without superuser or BYPASSRLS', group_name;
        ELSIF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = group_name) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', group_name);
        END IF;
    END LOOP;
END;
$roles$;

REVOKE ALL ON SCHEMA staging, dw, audit FROM PUBLIC;
REVOKE EXECUTE ON PROCEDURE dw.load_staged_batch(text, boolean) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.record_failed_load(text, boolean, text, text) FROM PUBLIC;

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

GRANT USAGE ON SCHEMA staging, dw, audit TO etl_service;
GRANT INSERT, TRUNCATE ON staging.stg_dim_date, staging.stg_dim_product,
    staging.stg_dim_store, staging.stg_fact_sales TO etl_service;
GRANT EXECUTE ON PROCEDURE dw.load_staged_batch(text, boolean) TO etl_service;
GRANT EXECUTE ON FUNCTION audit.record_failed_load(text, boolean, text, text) TO etl_service;
GRANT SELECT (run_id, batch_name, load_mode, date_rows_applied, product_rows_applied,
    store_rows_applied, accepted_rows, review_rows, sales_inserted, rejected_rows,
    quarantine_inserted) ON audit.etl_run_log TO etl_service;

GRANT USAGE ON SCHEMA dw TO bi_analyst, store_manager;
GRANT USAGE ON SCHEMA audit TO store_manager, auditor;
GRANT SELECT ON dw.dim_date, dw.dim_product, dw.dim_store, dw.fact_sales
    TO bi_analyst, store_manager;
GRANT SELECT ON audit.etl_run_log, audit.failed_loads, audit.rejected_records,
    audit.dim_change_audit TO auditor;

ALTER TABLE dw.dim_store ENABLE ROW LEVEL SECURITY;
ALTER TABLE dw.fact_sales ENABLE ROW LEVEL SECURITY;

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
