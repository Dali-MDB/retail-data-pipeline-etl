BEGIN;

CREATE TABLE audit.etl_run_log (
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

CREATE INDEX etl_run_log_batch_idx ON audit.etl_run_log (batch_name, run_id);

CREATE TABLE audit.rejected_records (
    rejection_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text NOT NULL,
    sale_id text,
    rejection_reason text NOT NULL,
    payload jsonb NOT NULL,
    quarantined_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX rejected_records_batch_idx ON audit.rejected_records (batch_name);

CREATE TABLE audit.dim_change_audit (
    change_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_name text NOT NULL,
    product_key integer NOT NULL,
    old_values jsonb NOT NULL,
    new_values jsonb NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

COMMIT;
