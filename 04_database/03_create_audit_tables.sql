BEGIN;

-- One row per committed call of dw.load_staged_batch.
-- staged/accepted/review/rejected describe how the batch was classified when it was first loaded.
-- *_applied, sales_inserted/updated/unchanged and quarantine_inserted describe what this run changed:
-- a replay keeps the first classification and changes nothing, so all its accepted sales are unchanged.
CREATE TABLE audit.etl_run_log (
    run_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text NOT NULL,
    run_token text NOT NULL,
    load_mode text NOT NULL CHECK (load_mode IN ('initial', 'incremental', 'replay')),
    input_fingerprint bytea NOT NULL,
    loaded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    date_rows_applied bigint NOT NULL,
    product_rows_applied bigint NOT NULL,
    store_rows_applied bigint NOT NULL,
    staged_rows bigint NOT NULL,
    accepted_rows bigint NOT NULL,
    review_rows bigint NOT NULL,
    reclassified_rows bigint NOT NULL,
    rejected_rows bigint NOT NULL,
    sales_inserted bigint NOT NULL,
    sales_updated bigint NOT NULL,
    sales_unchanged bigint NOT NULL,
    quarantine_inserted bigint NOT NULL,
    attempted_by name NOT NULL DEFAULT session_user,
    CONSTRAINT etl_run_staged_reconciles CHECK (staged_rows = accepted_rows + rejected_rows),
    CONSTRAINT etl_run_accepted_reconciles
        CHECK (accepted_rows = sales_inserted + sales_updated + sales_unchanged),
    CONSTRAINT etl_run_quarantine_reconciles
        CHECK (quarantine_inserted = CASE WHEN load_mode = 'replay' THEN 0 ELSE rejected_rows END)
);
CREATE INDEX etl_run_log_batch_idx ON audit.etl_run_log (batch_name, run_id);
-- A batch enters the warehouse once; every later run of the same batch is a replay.
CREATE UNIQUE INDEX etl_run_log_first_load_idx ON audit.etl_run_log (batch_name) WHERE load_mode <> 'replay';
CREATE UNIQUE INDEX etl_run_log_content_idx ON audit.etl_run_log (input_fingerprint) WHERE load_mode <> 'replay';

-- One row per rejected occurrence. payload is the row prepared by KNIME, raw_payload the original line.
CREATE TABLE audit.rejected_records (
    rejection_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text NOT NULL,
    source_row bigint,
    sale_id text,
    rejection_reason text NOT NULL,
    payload jsonb NOT NULL,
    raw_payload jsonb,
    quarantined_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (batch_name, source_row)
);

CREATE TABLE audit.dim_change_audit (
    change_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text,
    product_key integer NOT NULL,
    old_values jsonb NOT NULL,
    new_values jsonb NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    changed_by name NOT NULL DEFAULT session_user
);
CREATE INDEX dim_change_audit_product_idx ON audit.dim_change_audit (product_key);

-- Before and after images of corrected or deleted sales.
CREATE TABLE audit.fact_change_audit (
    change_id  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text,
    operation  text NOT NULL CHECK (operation IN ('UPDATE', 'DELETE')),
    sale_id    bigint NOT NULL,
    old_values jsonb NOT NULL,
    new_values jsonb,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    changed_by name NOT NULL DEFAULT session_user
);
CREATE INDEX fact_change_audit_sale_idx ON audit.fact_change_audit (sale_id);

-- One row per failed attempt. The error text stays in the task log: it can contain data or a host name.
-- final_failure is false while Airflow still has retries left.
CREATE TABLE audit.failed_loads (
    failure_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text NOT NULL,
    run_token text NOT NULL,
    task_id text NOT NULL,
    try_number integer NOT NULL DEFAULT 1 CHECK (try_number > 0),
    error_category text NOT NULL CHECK (error_category IN
        ('DATABASE', 'DATA_CONTRACT', 'DATA_QUALITY', 'FILE', 'KNIME', 'TASK_KILLED', 'OTHER')),
    exception_type text NOT NULL,
    sqlstate text CHECK (sqlstate ~ '^[A-Z0-9]{5}$'),
    final_failure boolean NOT NULL DEFAULT true,
    attempted_by name NOT NULL DEFAULT session_user,
    failed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    resolved_at timestamptz,
    resolution_note text,
    UNIQUE (run_token, task_id, try_number)
);

-- Written by 05_airflow/scripts/run_dq_checks.py. Every execution is kept; run_token separates them.
CREATE TABLE audit.dq_checks_log (
    check_id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name  text NOT NULL,
    run_token   text NOT NULL,
    check_name  text NOT NULL,
    table_name  text NOT NULL,
    status      text NOT NULL CHECK (status IN ('PASS', 'FAIL')),
    failed_rows bigint NOT NULL,
    details     text,
    checked_at  timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX dq_checks_log_batch_idx ON audit.dq_checks_log (batch_name, check_name, check_id DESC);

-- One row per successful refresh of the four dashboard views, with the warehouse state they show.
CREATE TABLE audit.dashboard_refresh_log (
    refresh_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    etl_run_id bigint REFERENCES audit.etl_run_log(run_id),
    run_token text NOT NULL,
    fact_rows bigint NOT NULL,
    total_revenue numeric NOT NULL,
    started_at timestamptz NOT NULL,
    refreshed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    refreshed_by name NOT NULL DEFAULT session_user
);

-- The first report of an attempt wins: the script knows the error, the Airflow callback only that
-- the task ended. The callback can still mark that attempt as the final one.
CREATE FUNCTION audit.record_failed_load(
    p_batch_name text, p_run_token text, p_task_id text, p_try_number integer,
    p_error_category text, p_exception_type text, p_sqlstate text, p_final boolean
) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path TO pg_catalog, pg_temp
AS $function$
    INSERT INTO audit.failed_loads AS f (batch_name, run_token, task_id, try_number,
        error_category, exception_type, sqlstate, final_failure)
    VALUES (p_batch_name, p_run_token, p_task_id, p_try_number,
        p_error_category, p_exception_type, p_sqlstate, p_final)
    ON CONFLICT (run_token, task_id, try_number)
        DO UPDATE SET final_failure = f.final_failure OR EXCLUDED.final_failure;
$function$;

-- Close a failure that no later run can clear, for example a mistyped batch name.
CREATE FUNCTION audit.resolve_failure(p_failure_id bigint, p_note text) RETURNS void
LANGUAGE plpgsql SET search_path TO pg_catalog, pg_temp
AS $function$
BEGIN
    IF btrim(coalesce(p_note, '')) = '' THEN
        RAISE EXCEPTION 'A resolution note is required';
    END IF;
    UPDATE audit.failed_loads SET resolved_at = clock_timestamp(), resolution_note = p_note
    WHERE failure_id = p_failure_id AND resolved_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No open failure with id %', p_failure_id;
    END IF;
END;
$function$;

CREATE FUNCTION audit.log_product_update() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO pg_catalog, pg_temp
AS $function$
BEGIN
    INSERT INTO audit.dim_change_audit (batch_name, product_key, old_values, new_values)
    VALUES (nullif(current_setting('retail_audit.batch_name', true), ''),
        NEW.product_key, to_jsonb(OLD), to_jsonb(NEW));
    RETURN NULL;  -- ignored for an AFTER trigger
END;
$function$;

CREATE TRIGGER audit_product_update
    AFTER UPDATE ON dw.dim_product
    FOR EACH ROW WHEN (OLD.* IS DISTINCT FROM NEW.*)
    EXECUTE FUNCTION audit.log_product_update();

CREATE FUNCTION audit.log_sale_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO pg_catalog, pg_temp
AS $function$
BEGIN
    INSERT INTO audit.fact_change_audit (batch_name, operation, sale_id, old_values, new_values)
    VALUES (nullif(current_setting('retail_audit.batch_name', true), ''), TG_OP, OLD.sale_id,
        to_jsonb(OLD), CASE WHEN TG_OP = 'UPDATE' THEN to_jsonb(NEW) END);
    RETURN NULL;
END;
$function$;

CREATE TRIGGER audit_sale_change
    AFTER UPDATE OR DELETE ON dw.fact_sales
    FOR EACH ROW EXECUTE FUNCTION audit.log_sale_change();

-- TRUNCATE does not fire row triggers: it would empty an audited table without a trace.
CREATE FUNCTION audit.forbid_truncate() RETURNS trigger
LANGUAGE plpgsql SET search_path TO pg_catalog, pg_temp
AS $function$
BEGIN
    RAISE EXCEPTION '% on %.% is not allowed: it would bypass the audit triggers',
        TG_OP, TG_TABLE_SCHEMA, TG_TABLE_NAME
        USING HINT = 'Use DELETE, or rebuild the database.';
END;
$function$;

CREATE TRIGGER no_truncate_sales BEFORE TRUNCATE ON dw.fact_sales
    FOR EACH STATEMENT EXECUTE FUNCTION audit.forbid_truncate();
CREATE TRIGGER no_truncate_products BEFORE TRUNCATE ON dw.dim_product
    FOR EACH STATEMENT EXECUTE FUNCTION audit.forbid_truncate();

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA audit FROM PUBLIC;

COMMIT;
