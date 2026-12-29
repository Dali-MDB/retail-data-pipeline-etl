"""Load one batch without Airflow, in a single strict transaction.

Difference with the DAG: there is no row-level quarantine by SQL. Rows already rejected by KNIME go to
quarantine, but one faulty row among the accepted ones cancels the whole batch.
"""

import argparse
import json
import sys
import uuid
from contextlib import closing
from pathlib import Path

import psycopg2

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "05_airflow" / "scripts"))

from load_staging import copy_csv, copy_raw_sales  # noqa: E402
from pipeline_common import (  # noqa: E402
    DATE_COLUMNS, PRODUCT_COLUMNS, SALES_COLUMNS, STORE_COLUMNS, batch_name, failure_category,
    get_pg_connection, project_root, run_transaction,
)


def load_batch(connection, *, batch, initial=False, allow_revert=False, dates=None, products=None,
               stores=None, sales=None, rejected=None, raw_sales=None):
    """Stage and load the given files in one transaction and return the run summary."""
    if initial and not all((dates, products, stores, sales)):
        raise ValueError("The initial load requires the date, product, store and sales files.")
    if not any((dates, products, stores, sales, rejected)):
        raise ValueError("Provide at least one CSV file.")

    def work(cursor):
        cursor.execute("TRUNCATE staging.stg_batch, staging.stg_dim_date, staging.stg_dim_product, "
                       "staging.stg_dim_store, staging.stg_fact_sales, staging.stg_raw_sales")
        cursor.execute("INSERT INTO staging.stg_batch (batch_name, run_token) VALUES (%s, %s)",
                       (batch, f"cli-{uuid.uuid4()}"))
        for path, table, header in (
            (dates, "stg_dim_date", DATE_COLUMNS),
            (products, "stg_dim_product", PRODUCT_COLUMNS),
            (stores, "stg_dim_store", STORE_COLUMNS),
            (sales, "stg_fact_sales", SALES_COLUMNS),
            (rejected, "stg_fact_sales", SALES_COLUMNS),
        ):
            if path:
                copy_csv(cursor, path, table, header)
        if raw_sales:
            copy_raw_sales(cursor, raw_sales)
        cursor.execute("CALL dw.load_staged_batch(%s, %s, NULL, %s)", (batch, initial, allow_revert))
        cursor.execute("""
            SELECT batch_name, load_mode, date_rows_applied, product_rows_applied, store_rows_applied,
                staged_rows, accepted_rows, review_rows, reclassified_rows, rejected_rows,
                sales_inserted, sales_updated, sales_unchanged, quarantine_inserted
            FROM audit.etl_run_log WHERE batch_name = %s ORDER BY run_id DESC LIMIT 1
        """, (batch,))
        return dict(zip((column.name for column in cursor.description), cursor.fetchone()))

    return run_transaction(connection, work)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--batch-name", required=True, type=batch_name, help="Use the same name when replaying a batch.")
    parser.add_argument("--initial", action="store_true", help="First load: requires the date, product, store and sales files.")
    parser.add_argument("--allow-revert", action="store_true", help="Accept values that return to a previous version.")
    parser.add_argument("--dates", type=Path, help="dim_date_processed.csv")
    parser.add_argument("--products", type=Path, help="dim_product_processed.csv")
    parser.add_argument("--stores", type=Path, help="dim_store_processed.csv")
    parser.add_argument("--sales", type=Path, help="validated_records.csv")
    parser.add_argument("--rejected", type=Path, help="rejected_records.csv, kept in quarantine")
    parser.add_argument("--raw-sales", type=Path, help="The delivered sales CSV, to keep the original rejected lines")
    args = parser.parse_args()
    project_root()  # loads .env

    try:
        with closing(get_pg_connection()) as connection:
            try:
                summary = load_batch(
                    connection, batch=args.batch_name, initial=args.initial, allow_revert=args.allow_revert,
                    dates=args.dates, products=args.products, stores=args.stores, sales=args.sales,
                    rejected=args.rejected, raw_sales=args.raw_sales,
                )
            except Exception as error:
                # The load has rolled back. Its trace needs another transaction, otherwise it would vanish too.
                try:
                    with connection, connection.cursor() as cursor:
                        cursor.execute(
                            "SELECT audit.record_failed_load(%s, %s, 'load_batch', 1, %s, %s, %s, true)",
                            (args.batch_name, f"cli-{uuid.uuid4()}", failure_category(error),
                             type(error).__name__, getattr(error, "pgcode", None)),
                        )
                except psycopg2.Error as audit_error:
                    print(f"Could not log the failure ({type(audit_error).__name__}).", file=sys.stderr)
                raise
    except Exception as error:  # the command boundary: report every error and stop with code 1
        parser.exit(1, f"{type(error).__name__}: {error}\n")
    print(json.dumps(summary))


if __name__ == "__main__":
    main()
