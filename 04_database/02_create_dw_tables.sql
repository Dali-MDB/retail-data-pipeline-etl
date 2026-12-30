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

-- The only definition of the revenue rule. The load, the CHECK constraints and the tests all use it.
-- numeric is exact: 6 * 47.44 = 284.64, so a reported 284.66 differs by exactly 0.02, not 0.0200000000000387.
CREATE FUNCTION dw.calculate_revenue(p_quantity integer, p_unit_price numeric, p_discount_pct numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN p_quantity * p_unit_price * (1 - p_discount_pct);

-- REVIEW when the difference is strictly greater than 0.02. NULL in, NULL out.
CREATE FUNCTION dw.revenue_check(p_revenue_difference numeric)
RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE
RETURN CASE WHEN p_revenue_difference > 0.02 THEN 'REVIEW'
            WHEN p_revenue_difference >= 0 THEN 'OK' END;

-- Grain: one row per sale_id, that is one product sold once. The source has no basket identifier.
CREATE TABLE dw.fact_sales (
    sale_id bigint PRIMARY KEY CHECK (sale_id > 0),
    customer_key integer NOT NULL CHECK (customer_key > 0),  -- no customer dimension is supplied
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
    CONSTRAINT fact_calculated_revenue_exact
        CHECK (calculated_revenue = dw.calculate_revenue(quantity, unit_price, discount_pct)),
    CONSTRAINT fact_revenue_difference_exact
        CHECK (revenue_difference = abs(revenue - calculated_revenue)),
    CONSTRAINT fact_revenue_check_rule
        CHECK (revenue_check = dw.revenue_check(revenue_difference)),
    CONSTRAINT fact_quality_status_rule
        CHECK ((quality_status = 'REVIEW') = (revenue_check = 'REVIEW'))
);

CREATE INDEX fact_sales_date_idx ON dw.fact_sales (date_key);
CREATE INDEX fact_sales_product_idx ON dw.fact_sales (product_key);
CREATE INDEX fact_sales_store_idx ON dw.fact_sales (store_key);

COMMIT;
