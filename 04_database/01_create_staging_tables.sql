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

-- Keep raw values, including invalid quantities and missing keys, for quarantine.
CREATE TABLE staging.stg_fact_sales (
    sale_id text, customer_key text, store_key text, product_key text, date_key text,
    time_of_day text, category text, discount_pct text, revenue text, unit_price text,
    quantity text, time_of_day_parsed text, business_check text, calculated_revenue text,
    revenue_difference text, revenue_check text, quality_status text
);

COMMIT;
