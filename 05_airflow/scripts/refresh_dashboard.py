"""Refresh the four dashboard materialized views. The Power BI file is refreshed separately, in Desktop."""

import argparse
import os
from contextlib import closing

from pipeline_common import batch_name, get_pg_connection, project_root, run_task, run_transaction


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--batch", default="manual_refresh", type=batch_name, help="Batch named in the failure log")
    args = parser.parse_args()

    def work() -> None:
        project_root()  # loads .env
        token = os.environ.get("ETL_RUN_TOKEN", "manual")
        with closing(get_pg_connection()) as conn:
            run_transaction(conn, lambda cursor: cursor.execute("CALL analytics.refresh_dashboard(%s)", (token,)))
            for notice in conn.notices:
                print(notice.strip())

    run_task("refresh_dashboard", args.batch, work)


if __name__ == "__main__":
    main()
