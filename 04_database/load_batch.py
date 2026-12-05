"""Load a KNIME batch using PostgreSQL client-side COPY."""

import argparse
import csv
import json
import os
import sys
from contextlib import closing
from pathlib import Path

import psycopg2
from psycopg2 import sql


DATE_FIELDS = frozenset("""
    date_key date year quarter month month_name week_of_year day_of_month
    day_of_week day_name is_weekend is_holiday holiday_name fiscal_year fiscal_quarter datedate_parsed
""".split())
PRODUCT_FIELDS = frozenset("""
    product_key product_id product_name category subcategory brand unit_cost list_price
""".split())
PRODUCT_PROCESSED_FIELDS = PRODUCT_FIELDS | {
    "product_name_clean", "category_clean", "subcategory_clean", "brand_clean"
}
STORE_FIELDS = frozenset("""
    store_key store_id store_name city region store_type opened_on
    store_name_clean city_clean region_clean store_type_clean
""".split())
SALES_FIELDS = frozenset("""
    sale_id customer_key store_key product_key date_key time_of_day category quantity
    discount_pct revenue unit_price time_of_day_parsed business_check calculated_revenue
    revenue_difference revenue_check quality_status
""".split())


def copy_csv(cursor, path, table, *accepted_headers):
    with Path(path).open(encoding="utf-8-sig", newline="") as source:
        columns = next(csv.reader(source, strict=True), [])
        if len(columns) != len(set(columns)) or set(columns) not in accepted_headers:
            raise ValueError(f"{path}: unexpected CSV header for {table}: {columns}")
        source.seek(0)
        command = sql.SQL("COPY {} ({}) FROM STDIN WITH (FORMAT CSV, HEADER TRUE)").format(
            sql.Identifier("staging", table),
            sql.SQL(", ").join(map(sql.Identifier, columns)),
        )
        cursor.copy_expert(command, source)


def load_batch(connection, *, batch_name, initial=False, dates=None, products=None,
               stores=None, sales=None, rejected=None):
    """Own a transaction on a dedicated connection and return the committed run summary."""
    if initial and not all((dates, products, stores, sales)):
        raise ValueError("Initial load requires date, product, store, and sales files.")
    if not any((dates, products, stores, sales, rejected)):
        raise ValueError("Provide at least one CSV file.")

    with connection, connection.cursor() as cursor:
        cursor.execute("""
            TRUNCATE staging.stg_dim_date, staging.stg_dim_product,
                staging.stg_dim_store, staging.stg_fact_sales
        """)
        for path, table, headers in (
            (dates, "stg_dim_date", (DATE_FIELDS,)),
            (products, "stg_dim_product", (PRODUCT_FIELDS, PRODUCT_PROCESSED_FIELDS)),
            (stores, "stg_dim_store", (STORE_FIELDS,)),
            (sales, "stg_fact_sales", (SALES_FIELDS,)),
            (rejected, "stg_fact_sales", (SALES_FIELDS,)),
        ):
            if path is not None:
                copy_csv(cursor, path, table, *headers)

        cursor.execute("CALL dw.load_staged_batch(%s, %s)", (batch_name, initial))
        cursor.execute("""
            SELECT batch_name, load_mode, date_rows_applied, product_rows_applied,
                store_rows_applied, accepted_rows, review_rows, sales_inserted,
                rejected_rows, quarantine_inserted
            FROM audit.etl_run_log
            WHERE batch_name = %s
            ORDER BY run_id DESC LIMIT 1
        """, (batch_name,))
        summary = dict(zip((column.name for column in cursor.description), cursor.fetchone()))
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dsn", help="Optional libpq connection string. Defaults to environment settings.")
    parser.add_argument("--batch-name", required=True, help="Use the same name when replaying a batch.")
    parser.add_argument("--initial", action="store_true", help="Require the exact Day 1 snapshot.")
    parser.add_argument("--dates", type=Path, help="KNIME processed date dimension CSV.")
    parser.add_argument("--products", type=Path, help="KNIME product dimension or Day 2 product updates CSV.")
    parser.add_argument("--stores", type=Path, help="KNIME processed store dimension CSV.")
    parser.add_argument("--sales", type=Path, help="KNIME validated or processed sales CSV.")
    parser.add_argument("--rejected", type=Path, help="Optional KNIME rejected records CSV for quarantine.")
    args = parser.parse_args()

    settings = {}
    if args.dsn is None:
        for parameter, standard, workshop in (
            ("host", "PGHOST", "PG_HOST"),
            ("port", "PGPORT", "PG_PORT"),
            ("dbname", "PGDATABASE", "PG_DB"),
            ("user", "PGUSER", "PG_USER"),
            ("password", "PGPASSWORD", "PG_PASSWORD"),
        ):
            if standard not in os.environ and workshop in os.environ:
                settings[parameter] = os.environ[workshop]
        if "PGDATABASE" not in os.environ:
            settings.setdefault("dbname", "retail_dw")

    try:
        with closing(psycopg2.connect(args.dsn or "", **settings)) as connection:
            try:
                summary = load_batch(
                    connection, batch_name=args.batch_name, initial=args.initial, dates=args.dates,
                    products=args.products, stores=args.stores, sales=args.sales, rejected=args.rejected,
                )
            except (psycopg2.Error, OSError, ValueError, csv.Error) as error:
                # The load has rolled back. Record diagnostics in a separate transaction.
                try:
                    with connection, connection.cursor() as cursor:
                        cursor.execute(
                            "SELECT audit.record_failed_load(%s, %s, %s, %s)",
                            (args.batch_name, args.initial, type(error).__name__, getattr(error, "pgcode", None)),
                        )
                except psycopg2.Error as audit_error:
                    print(f"Could not record the failed load ({type(audit_error).__name__}).", file=sys.stderr)
                raise
    except (psycopg2.Error, OSError, ValueError, csv.Error) as error:
        parser.exit(1, f"{error}\n")
    print(json.dumps(summary))


if __name__ == "__main__":
    main()
