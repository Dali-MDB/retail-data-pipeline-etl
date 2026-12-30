"""Print what the audit tables say about a batch, and fail if its rows do not reconcile."""

import argparse
from contextlib import closing

from pipeline_common import DataQualityError, batch_name, get_pg_connection, project_root, run_task


def table(cursor, title: str, query: str, parameters: tuple = ()) -> list[dict]:
    cursor.execute(query, parameters)
    names = [column.name for column in cursor.description]
    rows = [dict(zip(names, row)) for row in cursor.fetchall()]
    print(f"\n{title}")
    for row in rows:
        print("  " + ", ".join(f"{name}={value}" for name, value in row.items()))
    return rows


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--batch", required=True, type=batch_name, help="Batch to summarise")
    batch = parser.parse_args().batch

    def work() -> None:
        project_root()  # loads .env
        with closing(get_pg_connection()) as conn, conn, conn.cursor() as cursor:
            table(cursor, "Latest run of the batch", """
                SELECT run_id, load_mode, sales_inserted, sales_updated, sales_unchanged, product_rows_applied,
                    quarantine_inserted, loaded_at::timestamp(0)
                FROM audit.etl_run_log WHERE batch_name = %s ORDER BY run_id DESC LIMIT 1""", (batch,))
            reconciled = table(cursor, "Reconciliation of its first load",
                               "SELECT * FROM audit.batch_reconciliation(%s)", (batch,))
            table(cursor, "Quality rules (latest result of each rule, then all executions)", """
                SELECT count(*) AS rules, count(*) FILTER (WHERE status = 'PASS') AS passed,
                    (SELECT count(*) FROM audit.dq_checks_log WHERE batch_name = %s) AS results_since_first_run
                FROM (SELECT DISTINCT ON (check_name) check_name, status FROM audit.dq_checks_log
                      WHERE batch_name = %s ORDER BY check_name, check_id DESC) latest""", (batch, batch))
            table(cursor, "Pipeline state", """
                SELECT pipeline_status, publication_status, open_failures, total_dw_sales, published_sales,
                    published_batch_name FROM analytics.v_pipeline_freshness""")
        if not reconciled or not reconciled[0]["balanced"]:
            raise DataQualityError(f"batch '{batch}' does not reconcile")

    run_task("audit_summary", batch, work)


if __name__ == "__main__":
    main()
