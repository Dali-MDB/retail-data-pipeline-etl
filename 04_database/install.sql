-- Create every database object, in dependency order, in an EMPTY dedicated database:
--     createdb retail_dw
--     psql -X -d retail_dw -f 04_database/install.sql
-- The script never drops a table: it stops if the warehouse already exists.
\set ON_ERROR_STOP on

DO $guard$
BEGIN
    IF current_setting('server_version_num')::integer < 160000 THEN
        RAISE EXCEPTION 'PostgreSQL 16 or later is required (pg_input_is_valid)';
    END IF;
    IF to_regclass('dw.fact_sales') IS NOT NULL THEN
        RAISE EXCEPTION 'Database % already contains a warehouse. Install into a new, empty database.',
            current_database();
    END IF;
END;
$guard$;

\ir 00_create_roles.sql
\ir 00_init_schemas.sql
\ir 01_create_staging_tables.sql
\ir 02_create_dw_tables.sql
\ir 03_create_audit_tables.sql
\ir 04_functions_and_procedures.sql
\ir 05_analytics_views.sql
\ir 06_rbac_and_rls.sql
\ir comments.sql
\echo Installation complete.
