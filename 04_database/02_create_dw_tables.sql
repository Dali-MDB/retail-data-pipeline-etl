BEGIN;

CREATE TABLE dw.dim_date (
    date_key integer PRIMARY KEY,
    date date NOT NULL UNIQUE,
    year integer NOT NULL,
    quarter integer NOT NULL CHECK (quarter BETWEEN 1 AND 4),
    month integer NOT NULL CHECK (month BETWEEN 1 AND 12),
    month_name text NOT NULL,
    week_of_year integer NOT NULL CHECK (week_of_year BETWEEN 1 AND 53),
    day_of_month integer NOT NULL CHECK (day_of_month BETWEEN 1 AND 31),
    day_of_week integer NOT NULL CHECK (day_of_week BETWEEN 1 AND 7),
    day_name text NOT NULL,
    is_weekend boolean NOT NULL,
    is_holiday boolean NOT NULL,
    holiday_name text,
    fiscal_year integer NOT NULL,
    fiscal_quarter integer NOT NULL CHECK (fiscal_quarter BETWEEN 1 AND 4),
    CHECK (date_key = year * 10000 + month * 100 + day_of_month),
    CHECK (year = extract(year FROM date) AND quarter = extract(quarter FROM date)
        AND month = extract(month FROM date) AND day_of_month = extract(day FROM date))
);

CREATE TABLE dw.dim_product (
    product_key integer PRIMARY KEY,
    product_id integer NOT NULL,
    product_name text NOT NULL CHECK (btrim(product_name) <> ''),
    category text NOT NULL CHECK (btrim(category) <> ''),
    subcategory text NOT NULL CHECK (btrim(subcategory) <> ''),
    brand text NOT NULL CHECK (btrim(brand) <> ''),
    unit_cost dw.positive_amount NOT NULL,
    list_price dw.positive_amount NOT NULL
);

CREATE TABLE dw.dim_store (
    store_key integer PRIMARY KEY,
    store_id integer NOT NULL,
    store_name text NOT NULL CHECK (btrim(store_name) <> ''),
    city text NOT NULL CHECK (btrim(city) <> ''),
    region text NOT NULL CHECK (btrim(region) <> ''),
    store_type text NOT NULL CHECK (store_type IN ('Standard', 'Outlet', 'Flagship')),
    opened_on date NOT NULL
);

CREATE TABLE dw.fact_sales (
    sale_id bigint PRIMARY KEY,
    customer_key integer NOT NULL,
    store_key integer NOT NULL REFERENCES dw.dim_store(store_key),
    product_key integer NOT NULL REFERENCES dw.dim_product(product_key),
    date_key integer NOT NULL REFERENCES dw.dim_date(date_key),
    time_of_day time NOT NULL,
    category text NOT NULL CHECK (btrim(category) <> ''),
    quantity integer NOT NULL CHECK (quantity > 0),
    discount_pct numeric NOT NULL CHECK (discount_pct BETWEEN 0 AND 0.30),
    revenue dw.positive_amount NOT NULL,
    unit_price dw.positive_amount NOT NULL,
    calculated_revenue dw.positive_amount NOT NULL,
    revenue_difference numeric NOT NULL CHECK (revenue_difference >= 0 AND revenue_difference < 'Infinity'::numeric),
    business_check text NOT NULL CHECK (business_check = 'OK'),
    revenue_check text NOT NULL CHECK (revenue_check IN ('OK', 'REVIEW')),
    quality_status text NOT NULL CHECK (quality_status IN ('PASS', 'REVIEW')),
    CHECK ((revenue_difference > 0.02) = (revenue_check = 'REVIEW')),
    CHECK ((quality_status = 'REVIEW') = (revenue_check = 'REVIEW'))
);

CREATE INDEX fact_sales_date_idx ON dw.fact_sales (date_key);
CREATE INDEX fact_sales_product_idx ON dw.fact_sales (product_key);
CREATE INDEX fact_sales_store_idx ON dw.fact_sales (store_key);

COMMIT;
