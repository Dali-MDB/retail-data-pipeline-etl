\set ON_ERROR_STOP on

-- Chapter 04: roles, privileges and row-level security.
-- Run as a PostgreSQL superuser after Day 1. Test roles and assignments are rolled back.
BEGIN;
SELECT 'retail_demo_manager_' || pg_backend_pid() AS demo_manager,
    'retail_demo_analyst_' || pg_backend_pid() AS demo_analyst \gset

CREATE ROLE :"demo_manager" NOLOGIN;
CREATE ROLE :"demo_analyst" NOLOGIN;
GRANT store_manager TO :"demo_manager";
GRANT bi_analyst TO :"demo_analyst";
INSERT INTO audit.store_manager_store VALUES (:'demo_manager', 1);

SET SESSION AUTHORIZATION :"demo_manager";
DO $manager$
BEGIN
    IF (SELECT array_agg(store_key ORDER BY store_key) FROM dw.dim_store)
        IS DISTINCT FROM ARRAY[1] THEN
        RAISE EXCEPTION 'Store manager can see incorrect store rows';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM dw.fact_sales WHERE store_key = 1)
        OR EXISTS (SELECT 1 FROM dw.fact_sales WHERE store_key <> 1) THEN
        RAISE EXCEPTION 'Store manager can see incorrect sales rows';
    END IF;
    BEGIN
        PERFORM 1 FROM audit.rejected_records LIMIT 1;
        RAISE EXCEPTION 'Store manager can read the quarantine audit';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'Verified store manager row scope and denied audit access';
    END;
END;
$manager$;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION :"demo_analyst";
DO $analyst$
BEGIN
    IF (SELECT count(*) FROM dw.dim_store) <> 20
        OR (SELECT count(DISTINCT store_key) FROM dw.fact_sales) <> 20 THEN
        RAISE EXCEPTION 'Analyst cannot see sales across all sample stores';
    END IF;
    RAISE NOTICE 'Verified analyst access across all 20 stores';
END;
$analyst$;
RESET SESSION AUTHORIZATION;
ROLLBACK;
