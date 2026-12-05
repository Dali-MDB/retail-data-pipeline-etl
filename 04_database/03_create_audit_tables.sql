BEGIN;

CREATE TABLE IF NOT EXISTS audit.etl_run_log (
    run_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text NOT NULL,
    load_mode text NOT NULL CHECK (load_mode IN ('initial', 'incremental')),
    input_fingerprint bytea NOT NULL,
    loaded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    date_rows_applied bigint NOT NULL,
    product_rows_applied bigint NOT NULL,
    store_rows_applied bigint NOT NULL,
    accepted_rows bigint NOT NULL,
    review_rows bigint NOT NULL,
    sales_inserted bigint NOT NULL,
    rejected_rows bigint NOT NULL,
    quarantine_inserted bigint NOT NULL
);

CREATE INDEX IF NOT EXISTS etl_run_log_batch_idx ON audit.etl_run_log (batch_name, run_id);

CREATE TABLE IF NOT EXISTS audit.rejected_records (
    rejection_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text NOT NULL,
    sale_id text,
    rejection_reason text NOT NULL,
    payload jsonb NOT NULL,
    quarantined_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX IF NOT EXISTS rejected_records_batch_idx ON audit.rejected_records (batch_name);

CREATE TABLE IF NOT EXISTS audit.dim_change_audit (
    change_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text NOT NULL,
    product_key integer NOT NULL,
    old_values jsonb NOT NULL,
    new_values jsonb NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE audit.etl_run_log ADD COLUMN IF NOT EXISTS attempted_by name;
ALTER TABLE audit.etl_run_log ALTER COLUMN attempted_by SET DEFAULT session_user;
ALTER TABLE audit.dim_change_audit ADD COLUMN IF NOT EXISTS changed_by name;
ALTER TABLE audit.dim_change_audit ALTER COLUMN changed_by SET DEFAULT session_user;
ALTER TABLE audit.dim_change_audit ALTER COLUMN batch_name DROP NOT NULL;

CREATE TABLE IF NOT EXISTS audit.failed_loads (
    failure_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text NOT NULL,
    load_mode text NOT NULL CHECK (load_mode IN ('initial', 'incremental')),
    exception_type text NOT NULL,
    sqlstate text CHECK (sqlstate ~ '^[A-Z0-9]{5}$'),
    attempted_by name NOT NULL DEFAULT session_user,
    failed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE OR REPLACE FUNCTION audit.record_failed_load(
    p_batch_name text, p_initial boolean, p_exception_type text, p_sqlstate text
) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path TO pg_catalog, pg_temp
AS $function$
    INSERT INTO audit.failed_loads (batch_name, load_mode, exception_type, sqlstate)
    VALUES (p_batch_name, CASE WHEN p_initial THEN 'initial' ELSE 'incremental' END,
        p_exception_type, p_sqlstate);
$function$;

CREATE OR REPLACE FUNCTION audit.log_product_update() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO pg_catalog, pg_temp
AS $function$
BEGIN
    INSERT INTO audit.dim_change_audit (batch_name, product_key, old_values, new_values)
    VALUES (nullif(current_setting('retail_audit.batch_name', true), ''),
        NEW.product_key, to_jsonb(OLD), to_jsonb(NEW));
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE TRIGGER audit_product_update
    AFTER UPDATE ON dw.dim_product
    FOR EACH ROW WHEN (OLD.* IS DISTINCT FROM NEW.*)
    EXECUTE FUNCTION audit.log_product_update();

REVOKE EXECUTE ON FUNCTION audit.record_failed_load(text, boolean, text, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.log_product_update() FROM PUBLIC;

COMMIT;
