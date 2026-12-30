"""Replace the staging tables with the KNIME outputs of one batch, in one transaction."""

import argparse
import csv
import io
import json
import os
import uuid
from contextlib import closing
from pathlib import Path

from psycopg2 import sql

from pipeline_common import (
    DataContractError, KNIME_OUTPUTS, RAW_SALES_COLUMNS, SOURCE_ROW_COLUMN, batch_name, check_header,
    file_digest, get_pg_connection, output_path, project_root, read_manifest, run_task, run_transaction,
)

STAGING_TABLES = ("stg_dim_date", "stg_dim_product", "stg_dim_store", "stg_fact_sales", "stg_raw_sales")

# validated_records.csv holds the PASS and REVIEW rows, rejected_records.csv the REJECT rows.
# fact_sales_processed.csv holds all three: loading it as well would stage the rejected rows twice.
LOAD_PLAN = (
    ("dim_date_processed.csv", "stg_dim_date"),
    ("dim_product_processed.csv", "stg_dim_product"),
    ("dim_store_processed.csv", "stg_dim_store"),
    ("validated_records.csv", "stg_fact_sales"),
    ("rejected_records.csv", "stg_fact_sales"),
)


def copy_csv(cursor, path: Path, table: str, expected: frozenset) -> None:
    with path.open(encoding="utf-8-sig", newline="") as source:
        columns = next(csv.reader(source, strict=True), [])
        check_header(path, columns, expected)
        source.seek(0)
        targets = ["knime_row_id" if name == SOURCE_ROW_COLUMN else name for name in columns]
        command = sql.SQL("COPY {} ({}) FROM STDIN WITH (FORMAT CSV, HEADER TRUE)").format(
            sql.Identifier("staging", table), sql.SQL(", ").join(map(sql.Identifier, targets)))
        cursor.copy_expert(command, source)


def copy_raw_sales(cursor, path: Path) -> None:
    """Keep the delivered lines, numbered like the KNIME RowID, to show rejected rows as they arrived."""
    with path.open(encoding="utf-8-sig", newline="") as source:
        reader = csv.DictReader(source, strict=True)
        check_header(path, reader.fieldnames or [], frozenset(RAW_SALES_COLUMNS))
        buffer = io.StringIO()
        writer = csv.writer(buffer)
        for number, row in enumerate(reader, start=1):
            writer.writerow((number, json.dumps(row)))
    buffer.seek(0)
    cursor.copy_expert("COPY staging.stg_raw_sales (source_row, raw_values) FROM STDIN WITH (FORMAT CSV)", buffer)


def stage(cursor, root: Path, batch: str, manifest: dict, run_token: str) -> None:
    # Same table order as staging.claim_batch, so that two runs cannot deadlock.
    cursor.execute("TRUNCATE staging.stg_batch, staging.stg_dim_date, staging.stg_dim_product, "
                   "staging.stg_dim_store, staging.stg_fact_sales, staging.stg_raw_sales")
    cursor.execute("INSERT INTO staging.stg_batch (batch_name, run_token) VALUES (%s, %s)", (batch, run_token))
    for name, table in LOAD_PLAN:
        if name in manifest["files"]:
            copy_csv(cursor, output_path(root, batch, name), table, KNIME_OUTPUTS[name])
            print(f"Loaded {name} -> staging.{table}")
        else:
            print(f"Skipped {name}: not supplied with this batch")
    copy_raw_sales(cursor, root / "02_data" / "raw" / batch / manifest["raw_sales"]["file"])

    # Every delivered line must come out of KNIME exactly once, accepted or rejected.
    cursor.execute("""
        SELECT count(*) FILTER (WHERE s.staging_row IS NULL), count(*) FILTER (WHERE r.source_row IS NULL)
        FROM staging.stg_raw_sales r FULL JOIN staging.stg_fact_sales s USING (source_row)
    """)
    lost, unknown = cursor.fetchone()
    if lost or unknown:
        raise DataContractError(f"{lost} raw line(s) missing from the KNIME outputs, {unknown} row(s) without a raw line")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--batch", required=True, type=batch_name, help="Batch folder, for example day1")
    batch = parser.parse_args().batch

    def work() -> None:
        root = project_root()
        manifest = read_manifest(root, batch)
        for name in ("validated_records.csv", "rejected_records.csv"):
            if name not in manifest["files"]:
                raise DataContractError(f"The manifest of '{batch}' does not list {name}")
        raw_sales = root / "02_data" / "raw" / batch / manifest["raw_sales"]["file"]
        if file_digest(raw_sales) != manifest["raw_sales"]["sha256"]:
            raise DataContractError(f"{raw_sales} changed since KNIME read it: run run_knime.py again")
        run_token = os.environ.get("ETL_RUN_TOKEN") or f"manual-{uuid.uuid4()}"
        with closing(get_pg_connection()) as conn:
            run_transaction(conn, lambda cursor: stage(cursor, root, batch, manifest, run_token))
            with conn, conn.cursor() as cursor:
                for table in STAGING_TABLES:
                    cursor.execute(sql.SQL("SELECT count(*) FROM {}").format(sql.Identifier("staging", table)))
                    print(f"  staging.{table}: {cursor.fetchone()[0]}")
        print(f"Batch '{batch}' staged by run {run_token}")

    run_task("load_staging", batch, work)


if __name__ == "__main__":
    main()
