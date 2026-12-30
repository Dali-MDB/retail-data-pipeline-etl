"""Back up the warehouse, or restore a backup into a new database and check the copy.

    python 04_database/backup_restore.py backup  --file ../backups/retail_dw.dump
    python 04_database/backup_restore.py restore --file ../backups/retail_dw.dump --database retail_dw_copy

Run it as the database owner. pg_dump and pg_restore must be in PATH or in the folder named by PG_BIN.
An existing file or database is never overwritten. Row counts and totals are saved next to the backup and
compared after the restore.
"""

import argparse
import json
import os
import subprocess
import sys
from contextlib import closing
from pathlib import Path

import psycopg2
from psycopg2 import sql

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "05_airflow" / "scripts"))

from pipeline_common import get_pg_connection, project_root  # noqa: E402

STATE = {
    "tables": """SELECT n.nspname || '.' || c.relname, (xpath('/row/n/text()',
            query_to_xml(format('SELECT count(*) AS n FROM %I.%I', n.nspname, c.relname), false, true, '')))[1]::text
        FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('staging', 'dw', 'audit', 'analytics') AND c.relkind IN ('r', 'm')""",
    "routines": """SELECT p.oid::regprocedure::text, md5(p.prosrc || p.prosecdef || coalesce(p.proacl::text, ''))
        FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname IN ('staging', 'dw', 'audit', 'analytics')""",
    "triggers": """SELECT t.tgrelid::regclass || '.' || t.tgname, pg_get_triggerdef(t.oid) FROM pg_trigger t
        WHERE NOT t.tgisinternal""",
    "constraints": """SELECT c.conrelid::regclass || '.' || c.conname, pg_get_constraintdef(c.oid) FROM pg_constraint c
        JOIN pg_namespace n ON n.oid = c.connamespace WHERE n.nspname IN ('staging', 'dw', 'audit')
          AND c.conrelid <> 0""",
    "policies": "SELECT schemaname || '.' || tablename || '.' || policyname, concat_ws(' ', roles, cmd, qual) FROM pg_policies",
    "privileges": """SELECT concat_ws(' ', table_schema, table_name, grantee, privilege_type), 'granted'
        FROM information_schema.role_table_grants
        WHERE grantee IN ('etl_service', 'bi_analyst', 'store_manager', 'auditor')""",
    "totals": """SELECT 'revenue', coalesce(sum(revenue), 0)::text FROM dw.fact_sales
        UNION ALL SELECT 'units', coalesce(sum(quantity), 0)::text FROM dw.fact_sales""",
}


def tool(name: str) -> str:
    return str(Path(os.environ["PG_BIN"]) / name) if os.environ.get("PG_BIN") else name


def client_environment(connection) -> dict:
    """Give the connection settings to pg_dump through the environment, never on the command line."""
    settings = connection.get_dsn_parameters()
    values = {"PGHOST": settings.get("host"), "PGPORT": settings["port"], "PGUSER": settings["user"],
              "PGDATABASE": settings["dbname"], "PGPASSWORD": connection.info.password}
    return {**os.environ, **{key: value for key, value in values.items() if value}}


def read_state(connection) -> dict:
    with connection, connection.cursor() as cursor:
        state = {}
        for name, query in STATE.items():
            cursor.execute(query)
            state[name] = {str(key): str(value) for key, value in sorted(cursor.fetchall())}
        return state


def backup(file: Path) -> None:
    description = file.with_suffix(".json")
    if file.exists() or description.exists():
        sys.exit(f"{file} or {description} already exists: choose another name.")
    file.parent.mkdir(parents=True, exist_ok=True)
    with closing(get_pg_connection()) as connection:
        state = read_state(connection)
        subprocess.run([tool("pg_dump"), "--format=custom", f"--file={file}"], env=client_environment(connection), check=True)
        if read_state(connection) != state:
            file.unlink()
            sys.exit("The database changed during the backup. Run it again when no load is active.")
    description.write_text(json.dumps(state, indent=1), encoding="utf-8")
    print(f"Backup written: {file} ({file.stat().st_size:,} bytes), {len(state['tables'])} tables and views described")


def restore(file: Path, database: str) -> None:
    expected = json.loads(file.with_suffix(".json").read_text(encoding="utf-8"))
    with closing(get_pg_connection()) as server:
        server.autocommit = True
        with server.cursor() as cursor:
            # Roles belong to the server: the dump grants rights to them but does not contain them.
            cursor.execute((Path(__file__).parent / "00_create_roles.sql").read_text(encoding="utf-8"))
            cursor.execute(sql.SQL("CREATE DATABASE {} TEMPLATE template0").format(sql.Identifier(database)))
        environment = {**client_environment(server), "PGDATABASE": database}
        subprocess.run([tool("pg_restore"), "--exit-on-error", "--single-transaction", "--no-owner",
                        f"--dbname={database}", str(file)], env=environment, check=True)

    os.environ["PGDATABASE"] = database
    with closing(get_pg_connection()) as copy:
        actual = read_state(copy)
    different = False
    for name in STATE:
        if name == "privileges":  # the owner of the copy may differ, the group rights may not
            same = set(expected[name]) == set(actual[name])
        else:
            same = expected[name] == actual[name]
        different |= not same
        print(f"  {'same' if same else 'DIFFERENT':9} {name}: {len(actual[name])}")
    if different:
        sys.exit(f"The copy {database} differs from the backup. It was kept for inspection.")
    print(f"Restored and verified: database {database}, revenue {actual['totals']['revenue']}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("action", choices=("backup", "restore"))
    parser.add_argument("--file", required=True, type=Path)
    parser.add_argument("--database", help="New database to create (restore only)")
    args = parser.parse_args()
    project_root()  # loads .env
    if args.action == "backup":
        backup(args.file)
    elif not args.database:
        parser.error("restore needs --database")
    else:
        restore(args.file, args.database)


if __name__ == "__main__":
    try:
        main()
    except (psycopg2.Error, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"ERROR: {error}")
