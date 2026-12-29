"""Quality gate of a staged batch: quarantine the faulty rows, then verify that the others can be loaded.

The gate passes when no accepted row is faulty. A batch can therefore pass and still have quarantined rows.
"""

import argparse
import os
from contextlib import closing

from pipeline_common import DataQualityError, batch_name, get_pg_connection, project_root, run_task, run_transaction

DQ_CHECKS = [
    (
        "non_empty_staging_sales",
        "staging.stg_fact_sales",
        "SELECT CASE WHEN count(*) = 0 THEN 1 ELSE 0 END FROM staging.stg_fact_sales",
        "Ensure staging.stg_fact_sales contains at least one row",
    ),
    (
        "null_keys_fact_sales",
        "staging.stg_fact_sales",
        """
        SELECT count(*)
        FROM staging.stg_fact_sales
        WHERE quality_status IN ('PASS', 'REVIEW')
          AND (
            coalesce(staging.safe_bigint(sale_id), 0) <= 0
            OR coalesce(staging.safe_integer(customer_key), 0) <= 0
            OR staging.safe_integer(store_key) IS NULL
            OR staging.safe_integer(product_key) IS NULL
            OR staging.safe_integer(date_key) IS NULL
          )
        """,
        "Accepted/review sales must have readable integer keys",
    ),
    (
        "non_positive_amounts_or_qty",
        "staging.stg_fact_sales",
        """
        SELECT count(*)
        FROM staging.stg_fact_sales
        WHERE quality_status IN ('PASS', 'REVIEW')
          AND (
            coalesce(staging.safe_integer(quantity), 0) <= 0
            OR coalesce(staging.safe_numeric(revenue), 0) <= 0
            OR coalesce(staging.safe_numeric(unit_price), 0) <= 0
            OR coalesce(staging.safe_numeric(discount_pct), -1) NOT BETWEEN 0 AND 0.30
          )
        """,
        "Accepted/review sales must have a positive whole quantity, positive revenue, unit_price and discount in [0, 0.30]",
    ),
    (
        "duplicate_sale_id_in_batch",
        "staging.stg_fact_sales",
        """
        SELECT count(*) FROM (
            SELECT staging.safe_bigint(sale_id)
            FROM staging.stg_fact_sales
            WHERE quality_status IN ('PASS', 'REVIEW')
            GROUP BY staging.safe_bigint(sale_id)
            HAVING count(*) > 1
        ) dups
        """,
        "No duplicate sale_id (compared as a number) allowed among PASS/REVIEW rows in a batch",
    ),
    (
        "ri_date_key",
        "staging.stg_fact_sales",
        """
        SELECT count(*)
        FROM staging.stg_fact_sales f
        WHERE f.quality_status IN ('PASS', 'REVIEW')
          AND NOT EXISTS (SELECT 1 FROM staging.stg_dim_date sd WHERE sd.date_key = staging.safe_integer(f.date_key))
          AND NOT EXISTS (SELECT 1 FROM dw.dim_date dd WHERE dd.date_key = staging.safe_integer(f.date_key))
        """,
        "All PASS/REVIEW sales date_key values must resolve in staging or dw.dim_date",
    ),
    (
        "ri_product_key",
        "staging.stg_fact_sales",
        """
        SELECT count(*)
        FROM staging.stg_fact_sales f
        WHERE f.quality_status IN ('PASS', 'REVIEW')
          AND NOT EXISTS (SELECT 1 FROM staging.stg_dim_product sp WHERE sp.product_key = staging.safe_integer(f.product_key))
          AND NOT EXISTS (SELECT 1 FROM dw.dim_product dp WHERE dp.product_key = staging.safe_integer(f.product_key))
        """,
        "All PASS/REVIEW sales product_key values must resolve in staging or dw.dim_product",
    ),
    (
        "ri_store_key",
        "staging.stg_fact_sales",
        """
        SELECT count(*)
        FROM staging.stg_fact_sales f
        WHERE f.quality_status IN ('PASS', 'REVIEW')
          AND NOT EXISTS (SELECT 1 FROM staging.stg_dim_store ss WHERE ss.store_key = staging.safe_integer(f.store_key))
          AND NOT EXISTS (SELECT 1 FROM dw.dim_store ds WHERE ds.store_key = staging.safe_integer(f.store_key))
        """,
        "All PASS/REVIEW sales store_key values must resolve in staging or dw.dim_store",
    ),
    (
        "valid_time_and_category",
        "staging.stg_fact_sales",
        """
        SELECT count(*)
        FROM staging.stg_fact_sales f
        LEFT JOIN staging.stg_dim_product sp ON sp.product_key = staging.safe_integer(f.product_key)
        LEFT JOIN dw.dim_product dp ON dp.product_key = staging.safe_integer(f.product_key)
        WHERE f.quality_status IN ('PASS', 'REVIEW')
          AND (staging.safe_time(f.time_of_day) IS NULL
               OR btrim(f.category) IS DISTINCT FROM
                  coalesce(sp.category_clean, btrim(sp.category), dp.category))
        """,
        "Accepted/review sales must have a valid time and the category of their product",
    ),
    (
        "valid_quality_status",
        "staging.stg_fact_sales",
        """
        SELECT count(*)
        FROM staging.stg_fact_sales
        WHERE quality_status IS NULL
           OR quality_status NOT IN ('PASS', 'REVIEW', 'REJECT')
           OR (quality_status = 'REJECT' AND (business_check IS NULL OR business_check = 'OK'))
        """,
        "All rows must have a valid KNIME quality_status and REJECT rows must have a rejection reason",
    ),
]

PROFILED_COLUMNS = ("sale_id", "customer_key", "product_key", "quantity", "discount_pct", "revenue", "unit_price")


def check_batch(cursor, batch: str, run_token: str | None, allow_revert: bool) -> list[str]:
    """Check the rows staged for this run and, if they pass, mark exactly these rows as validated."""
    if run_token is None:
        # Manual use: take the token written by load_staging.py. The lock below still protects the rows.
        cursor.execute("SELECT run_token FROM staging.stg_batch WHERE batch_name = %s", (batch,))
        row = cursor.fetchone()
        run_token = row[0] if row else ""
    cursor.execute("SELECT (staging.claim_batch(%s, %s)).run_token", (batch, run_token))

    cursor.execute("SELECT column_name, missing_rows, distinct_values FROM staging.profile_table('stg_fact_sales') "
                   "WHERE column_name = ANY(%s)", (list(PROFILED_COLUMNS),))
    print("Profile of staging.stg_fact_sales (missing / distinct): "
          + ", ".join(f"{name} {missing}/{distinct}" for name, missing, distinct in cursor.fetchall()))

    cursor.execute("SELECT * FROM staging.apply_sql_rules(%s)", (allow_revert,))
    for reason, rows in cursor.fetchall():
        print(f"  [QUARANTINE] {reason}: {rows} row(s)")

    failures = []
    for check_name, table_name, query, description in DQ_CHECKS:
        cursor.execute(query)
        failed_rows = int(cursor.fetchone()[0])
        status = "PASS" if failed_rows == 0 else "FAIL"
        cursor.execute(
            "INSERT INTO audit.dq_checks_log (batch_name, run_token, check_name, table_name, status, failed_rows, details) "
            "VALUES (%s, %s, %s, %s, %s, %s, %s)",
            (batch, run_token, check_name, table_name, status, failed_rows, description),
        )
        print(f"  [{status}] {check_name}: failed_rows={failed_rows}")
        if failed_rows:
            failures.append(f"{check_name} ({failed_rows} rows)")
    if not failures:
        cursor.execute("UPDATE staging.stg_batch SET validated_at = clock_timestamp()")
    return failures


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--batch", required=True, type=batch_name, help="Batch name being validated")
    parser.add_argument("--allow-revert", action="store_true", help="Accept a sale that returns to a previous version")
    args = parser.parse_args()

    def work() -> None:
        project_root()  # loads .env
        with closing(get_pg_connection()) as conn:
            failures = run_transaction(
                conn, lambda cursor: check_batch(cursor, args.batch, os.environ.get("ETL_RUN_TOKEN"), args.allow_revert))
        # Raised after COMMIT, so that the failed results stay in audit.dq_checks_log.
        if failures:
            raise DataQualityError("quality gate refused: " + ", ".join(failures))
        print(f"All {len(DQ_CHECKS)} DQ checks passed for batch '{args.batch}'.")

    run_task("run_dq_checks", args.batch, work)


if __name__ == "__main__":
    main()
