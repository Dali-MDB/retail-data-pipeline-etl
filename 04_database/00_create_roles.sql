-- Group roles belong to the server, not to one database: pg_dump does not save them.
-- Run this file first, both for a new installation and before a restore on another server.
BEGIN;

DO $roles$
DECLARE
    v_groups constant text[] := ARRAY['etl_service', 'bi_analyst', 'store_manager', 'auditor'];
    v_group text;
BEGIN
    FOREACH v_group IN ARRAY v_groups LOOP
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_group
            AND (rolcanlogin OR rolsuper OR rolbypassrls)) THEN
            RAISE EXCEPTION '% must be a NOLOGIN group without superuser or BYPASSRLS', v_group;
        ELSIF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_group) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', v_group);
            RAISE NOTICE 'Created group role %', v_group;
        END IF;
    END LOOP;
END;
$roles$;

COMMIT;
