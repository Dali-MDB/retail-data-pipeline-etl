import argparse
import csv
import os
import sys
from contextlib import closing
from pathlib import Path

import psycopg2
from psycopg2 import sql

STAGING_TABLES = (
    "stg_dim_date",
    "stg_dim_product",
    "stg_dim_store",
    "stg_fact_sales",
)

EXPECTED_COLUMNS = {
    "stg_dim_date": frozenset(
        {
            "date_key", "date", "year", "quarter", "month", "month_name",
            "week_of_year", "day_of_month", "day_of_week", "day_name",
            "is_weekend", "is_holiday", "holiday_name", "fiscal_year",
            "fiscal_quarter", "datedate_parsed",
        }
    ),
    "stg_dim_product": frozenset(
        {
            "product_key", "product_id", "product_name", "category",
            "subcategory", "brand", "unit_cost", "list_price",
            "product_name_clean", "category_clean", "subcategory_clean",
            "brand_clean",
        }
    ),
    "stg_dim_store": frozenset(
        {
            "store_key", "store_id", "store_name", "city", "region",
            "store_type", "opened_on", "store_name_clean", "city_clean",
            "region_clean", "store_type_clean",
        }
    ),
    "stg_fact_sales": frozenset(
        {
            "sale_id", "customer_key", "store_key", "product_key", "date_key",
            "time_of_day", "category", "quantity", "discount_pct", "revenue",
            "unit_price", "time_of_day_parsed", "business_check",
            "calculated_revenue", "revenue_difference", "revenue_check",
            "quality_status",
        }
    ),
}


def load_env(env_path: Path) -> None:
    if not env_path.exists():
        return
    for line in env_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        os.environ.setdefault(key.strip(), val.strip().strip('"').strip("'"))


def resolve_project_root(repo_root: Path) -> Path:
    env_root = os.environ.get("PROJECT_ROOT")
    if env_root and Path(env_root).exists():
        return Path(env_root)
    return repo_root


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


def copy_csv(cursor, csv_path: Path, table: str) -> None:
    with csv_path.open(encoding="utf-8-sig", newline="") as source:
        columns = next(csv.reader(source, strict=True), [])
        expected = EXPECTED_COLUMNS[table]
        if len(columns) != len(set(columns)) or set(columns) != expected:
            raise ValueError(f"{csv_path}: unexpected CSV header for staging.{table}: {columns}")
        source.seek(0)
        command = sql.SQL("COPY {} ({}) FROM STDIN WITH (FORMAT CSV, HEADER TRUE)").format(
            sql.Identifier("staging", table),
            sql.SQL(", ").join(map(sql.Identifier, columns)),
        )
        cursor.copy_expert(command, source)


def main() -> None:
    parser = argparse.ArgumentParser(description="Truncate staging tables and bulk-load processed KNIME CSVs.")
    parser.add_argument("--batch", default="day1", help="Batch folder under 02_data/processed/ (e.g., day1, day2)")
    parser.add_argument(
        "--include-quarantine",
        action="store_true",
        help="Also load 02_data/quarantine/rejected_records.csv into staging.stg_fact_sales",
    )
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    load_env(repo_root / ".env")
    project_root = resolve_project_root(repo_root)

    processed_dir = project_root / "02_data" / "processed" / args.batch
    if not processed_dir.exists():
        print(f"ERROR: Processed batch directory not found: {processed_dir}", file=sys.stderr)
        sys.exit(1)

    is_initial = args.batch == "day1"
    sales_file = processed_dir / "validated_records.csv"
    if not sales_file.exists():
        sales_file = processed_dir / "fact_sales_processed.csv"

    load_plan = [
        ("stg_dim_date", processed_dir / "dim_date_processed.csv", is_initial),
        ("stg_dim_product", processed_dir / "dim_product_processed.csv", is_initial),
        ("stg_dim_store", processed_dir / "dim_store_processed.csv", is_initial),
        ("stg_fact_sales", sales_file, True),
    ]

    if args.include_quarantine:
        quarantine_file = project_root / "02_data" / "quarantine" / "rejected_records.csv"
        if quarantine_file.exists():
            load_plan.append(("stg_fact_sales", quarantine_file, False))

    for table, path, required in load_plan:
        if required and not path.exists():
            print(f"ERROR: Required processed CSV missing for staging.{table}: {path}", file=sys.stderr)
            sys.exit(1)

    try:
        with closing(get_pg_connection()) as conn:
            with conn, conn.cursor() as cursor:
                cursor.execute(
                    "TRUNCATE staging.stg_dim_date, staging.stg_dim_product, "
                    "staging.stg_dim_store, staging.stg_fact_sales"
                )
                for table, path, _ in load_plan:
                    if path.exists():
                        copy_csv(cursor, path, table)
                        print(f"Loaded {path.name} -> staging.{table}")

                print(f"\nStaging row counts for batch '{args.batch}':")
                for table in STAGING_TABLES:
                    cursor.execute(sql.SQL("SELECT count(*) FROM {}").format(sql.Identifier("staging", table)))
                    count = cursor.fetchone()[0]
                    print(f"  staging.{table}: {count}")
    except (psycopg2.Error, OSError, ValueError, csv.Error) as exc:
        print(f"ERROR loading staging for batch '{args.batch}': {exc}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
