"""Load the validated staging rows into the warehouse, in one transaction."""

import argparse
import os
from contextlib import closing

from pipeline_common import batch_name, get_pg_connection, project_root, run_task, run_transaction


def load(cursor, batch: str, run_token: str | None, allow_revert: bool) -> dict:
    if run_token is None:
        cursor.execute("SELECT run_token FROM staging.stg_batch WHERE batch_name = %s", (batch,))
        row = cursor.fetchone()
        run_token = row[0] if row else ""
    # The first batch of an empty warehouse is the full load. Every other batch is incremental.
    cursor.execute("SELECT NOT EXISTS (SELECT 1 FROM dw.fact_sales) AND NOT EXISTS (SELECT 1 FROM dw.dim_product)")
    initial = cursor.fetchone()[0]
    cursor.execute("CALL dw.load_staged_batch(%s, %s, %s, %s)", (batch, initial, run_token, allow_revert))
    cursor.execute("""
        SELECT load_mode, staged_rows, accepted_rows, review_rows, reclassified_rows, rejected_rows, sales_inserted,
            sales_updated, sales_unchanged, product_rows_applied, quarantine_inserted
        FROM audit.etl_run_log WHERE batch_name = %s ORDER BY run_id DESC LIMIT 1
    """, (batch,))
    return dict(zip((column.name for column in cursor.description), cursor.fetchone()))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--batch", required=True, type=batch_name, help="Batch to load")
    parser.add_argument("--allow-revert", action="store_true",
                        help="Accept product or sale values that return to a previous version")
    args = parser.parse_args()

    def work() -> None:
        project_root()  # loads .env
        with closing(get_pg_connection()) as conn:
            summary = run_transaction(
                conn, lambda cursor: load(cursor, args.batch, os.environ.get("ETL_RUN_TOKEN"), args.allow_revert))
        print(f"Loaded batch '{args.batch}': " + ", ".join(f"{key}={value}" for key, value in summary.items()))

    run_task("load_dw", args.batch, work)


if __name__ == "__main__":
    main()
