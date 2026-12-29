BEGIN;

CREATE TABLE staging.stg_dim_date (
    date_key integer, date date, year integer, quarter integer,
    month integer, month_name text, week_of_year integer, day_of_month integer,
    day_of_week integer, day_name text, is_weekend boolean, is_holiday boolean,
    holiday_name text, fiscal_year integer, fiscal_quarter integer, datedate_parsed date
);

CREATE TABLE staging.stg_dim_product (
    product_key integer, product_id integer, product_name text, category text,
    subcategory text, brand text, unit_cost numeric, list_price numeric,
    product_name_clean text, category_clean text, subcategory_clean text, brand_clean text
);

CREATE TABLE staging.stg_dim_store (
    store_key integer, store_id integer, store_name text, city text, region text,
    store_type text, opened_on date, store_name_clean text, city_clean text,
    region_clean text, store_type_clean text
);

-- KNIME output, kept as text: an unreadable value must reach quarantine, not stop the COPY.
-- knime_row_id is the RowID of the CSV reader ("Row0" = first data line of the raw file).
-- source_row is unique, so one raw line cannot be staged both as accepted and as rejected.
CREATE TABLE staging.stg_fact_sales (
    staging_row bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    knime_row_id text,
    source_row bigint GENERATED ALWAYS AS (substring(knime_row_id FROM '^Row([0-9]{1,15})$')::bigint + 1) STORED UNIQUE,
    sale_id text, customer_key text, store_key text, product_key text, date_key text,
    time_of_day text, category text, discount_pct text, revenue text, unit_price text,
    quantity text, time_of_day_parsed text, business_check text, calculated_revenue text,
    revenue_difference text, revenue_check text, quality_status text
);

-- The sales lines exactly as delivered, before KNIME. They give each rejected row its original values.
CREATE TABLE staging.stg_raw_sales (
    source_row bigint PRIMARY KEY,
    raw_values jsonb NOT NULL
);

-- One row that says which batch and which execution own the current staging contents.
-- A new load replaces it, so validated_at always refers to the rows present in staging.
CREATE TABLE staging.stg_batch (
    only_row boolean PRIMARY KEY DEFAULT true CHECK (only_row),
    batch_name text NOT NULL CHECK (btrim(batch_name) <> ''),
    run_token text NOT NULL CHECK (btrim(run_token) <> ''),
    staged_xact xid8 NOT NULL DEFAULT pg_current_xact_id(),
    staged_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    validated_at timestamptz
);

COMMIT;
