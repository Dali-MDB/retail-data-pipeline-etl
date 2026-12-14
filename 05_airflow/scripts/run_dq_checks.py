import argparse
import os
import sys
from contextlib import closing
from pathlib import Path

import psycopg2


def load_env(env_path: Path) -> None:
    if not env_path.exists():
        return
    for line in env_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        os.environ.setdefault(key.strip(), val.strip().strip('"').strip("'"))


def get_pg_connection():
    params = {
        "host": os.environ.get("PGHOST") or os.environ.get("PG_HOST", "localhost"),
        "port": os.environ.get("PGPORT") or os.environ.get("PG_PORT", "5432"),
        "dbname": os.environ.get("PGDATABASE") or os.environ.get("PG_DB", "retail_dw"),
        "user": os.environ.get("PGUSER") or os.environ.get("PG_USER", "postgres"),
    }
    password = os.environ.get("PGPASSWORD") or os.environ.get("PG_PASSWORD")
    if password and password != "put_your_password_here":
        params["password"] = password
    return psycopg2.connect(**params)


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
            nullif(btrim(sale_id), '') IS NULL
            OR nullif(btrim(customer_key), '') IS NULL
            OR nullif(btrim(store_key), '') IS NULL
            OR nullif(btrim(product_key), '') IS NULL
            OR nullif(btrim(date_key), '') IS NULL
          )
        """,
        "Accepted/review sales must have non-null surrogate/business keys",
    ),
    (
        "non_positive_amounts_or_qty",
        "staging.stg_fact_sales",
        """
        SELECT count(*)
        FROM staging.stg_fact_sales
        WHERE quality_status IN ('PASS', 'REVIEW')
          AND (
            quantity::numeric <= 0
            OR revenue::numeric <= 0
            OR unit_price::numeric <= 0
            OR discount_pct::numeric < 0
            OR discount_pct::numeric > 0.30
          )
        """,
        "Accepted/review sales must have positive quantity, revenue, unit_price and discount in [0, 0.30]",
    ),
    (
        "duplicate_sale_id_in_batch",
        "staging.stg_fact_sales",
        """
        SELECT count(*) FROM (
            SELECT sale_id
            FROM staging.stg_fact_sales
            WHERE quality_status IN ('PASS', 'REVIEW')
            GROUP BY sale_id
            HAVING count(*) > 1
        ) dups
        """,
        "No duplicate sale_id allowed among PASS/REVIEW rows in a batch",
    ),
    (
        "ri_date_key",
        "staging.stg_fact_sales",
        """
        SELECT count(*)
        FROM staging.stg_fact_sales f
        WHERE f.quality_status IN ('PASS', 'REVIEW')
          AND NOT EXISTS (SELECT 1 FROM staging.stg_dim_date sd WHERE sd.date_key = f.date_key::integer)
          AND NOT EXISTS (SELECT 1 FROM dw.dim_date dd WHERE dd.date_key = f.date_key::integer)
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
          AND NOT EXISTS (SELECT 1 FROM staging.stg_dim_product sp WHERE sp.product_key = f.product_key::integer)
          AND NOT EXISTS (SELECT 1 FROM dw.dim_product dp WHERE dp.product_key = f.product_key::integer)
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
          AND NOT EXISTS (SELECT 1 FROM staging.stg_dim_store ss WHERE ss.store_key = f.store_key::integer)
          AND NOT EXISTS (SELECT 1 FROM dw.dim_store ds WHERE ds.store_key = f.store_key::integer)
        """,
        "All PASS/REVIEW sales store_key values must resolve in staging or dw.dim_store",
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


def main() -> None:
    parser = argparse.ArgumentParser(description="Run post-staging DQ checks and log results to audit.dq_checks_log.")
    parser.add_argument("--batch", default="day1", help="Batch name being validated (e.g., day1, day2)")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    load_env(repo_root / ".env")

    failures: list[tuple[str, int, str]] = []

    try:
        with closing(get_pg_connection()) as conn:
            with conn, conn.cursor() as cursor:
                cursor.execute(
                    """
                    CREATE TABLE IF NOT EXISTS audit.dq_checks_log (
                        check_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
                        batch_name text NOT NULL,
                        check_name text NOT NULL,
                        table_name text NOT NULL,
                        status text NOT NULL CHECK (status IN ('PASS', 'FAIL')),
                        failed_rows bigint NOT NULL,
                        details text,
                        checked_at timestamptz NOT NULL DEFAULT clock_timestamp()
                    )
                    """
                )

                print(f"Running DQ checks for batch '{args.batch}':")
                for check_name, table_name, query, description in DQ_CHECKS:
                    cursor.execute(query)
                    failed_rows = int(cursor.fetchone()[0])
                    status = "PASS" if failed_rows == 0 else "FAIL"
                    cursor.execute(
                        """
                        INSERT INTO audit.dq_checks_log (batch_name, check_name, table_name, status, failed_rows, details)
                        VALUES (%s, %s, %s, %s, %s, %s)
                        """,
                        (args.batch, check_name, table_name, status, failed_rows, description),
                    )
                    print(f"  [{status}] {check_name} ({table_name}): failed_rows={failed_rows}")
                    if failed_rows > 0:
                        failures.append((check_name, failed_rows, description))
    except psycopg2.Error as exc:
        print(f"ERROR running DQ checks for batch '{args.batch}': {exc}", file=sys.stderr)
        sys.exit(1)

    if failures:
        print("\nCRITICAL DQ CHECK FAILURES:", file=sys.stderr)
        for name, count, desc in failures:
            print(f"  - {name}: {count} failing rows ({desc})", file=sys.stderr)
        sys.exit(1)

    print(f"\nAll {len(DQ_CHECKS)} DQ checks passed for batch '{args.batch}'.")


if __name__ == "__main__":
    main()
