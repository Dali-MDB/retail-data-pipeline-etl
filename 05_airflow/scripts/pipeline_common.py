"""Settings, database access, output contract and failure log shared by the DAG and its task scripts."""

import csv
import hashlib
import json
import os
import re
import sys
import time
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path

import psycopg2
from psycopg2 import errors

MANIFEST_NAME = "batch_manifest.json"
SOURCE_ROW_COLUMN = "row ID"  # header written by the KNIME CSV Writer for the RowID

RAW_SALES_COLUMNS = (
    "sale_id", "customer_key", "store_key", "product_key", "date_key", "time_of_day",
    "category", "quantity", "discount_pct", "revenue", "unit_price",
)
SALES_COLUMNS = frozenset(RAW_SALES_COLUMNS) | {
    SOURCE_ROW_COLUMN, "time_of_day_parsed", "business_check", "calculated_revenue",
    "revenue_difference", "revenue_check", "quality_status",
}
DATE_COLUMNS = frozenset({
    "date_key", "date", "year", "quarter", "month", "month_name", "week_of_year", "day_of_month",
    "day_of_week", "day_name", "is_weekend", "is_holiday", "holiday_name", "fiscal_year",
    "fiscal_quarter", "datedate_parsed",
})
PRODUCT_COLUMNS = frozenset({
    "product_key", "product_id", "product_name", "category", "subcategory", "brand", "unit_cost",
    "list_price", "product_name_clean", "category_clean", "subcategory_clean", "brand_clean",
})
STORE_COLUMNS = frozenset({
    "store_key", "store_id", "store_name", "city", "region", "store_type", "opened_on",
    "store_name_clean", "city_clean", "region_clean", "store_type_clean",
})

# File written by KNIME -> expected header. rejected_records.csv is published in the quarantine folder.
KNIME_OUTPUTS = {
    "dim_date_processed.csv": DATE_COLUMNS,
    "dim_product_processed.csv": PRODUCT_COLUMNS,
    "dim_store_processed.csv": STORE_COLUMNS,
    "fact_sales_processed.csv": SALES_COLUMNS,
    "validated_records.csv": SALES_COLUMNS,
    "fact_sales_pass.csv": SALES_COLUMNS,
    "fact_sales_review.csv": SALES_COLUMNS,
    "rejected_records.csv": SALES_COLUMNS,
}


class DataContractError(Exception):
    """The files of a batch do not respect the agreed contract."""


class DataQualityError(Exception):
    """The quality gate refused the batch."""


class KnimeError(Exception):
    """KNIME stopped with an error or did not write its outputs."""


# ---------------------------------------------------------------- settings

def load_env(env_path: Path) -> None:
    if not env_path.exists():
        return
    for line in env_path.read_text(encoding="utf-8-sig").splitlines():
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


def project_root() -> Path:
    repo_root = Path(__file__).resolve().parents[2]
    load_env(repo_root / ".env")
    return resolve_project_root(repo_root)


def batch_name(value: str) -> str:
    """Batch names become folder names, so they keep a safe alphabet."""
    if not re.fullmatch(r"[A-Za-z0-9_-]+", value):
        raise ValueError("a batch name contains letters, digits, '_' and '-' only")
    return value


# ---------------------------------------------------------------- database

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
    # A task gives up after two minutes behind another run instead of blocking until its timeout.
    return psycopg2.connect(options="-c lock_timeout=120000", **params)


def run_transaction(connection, work, attempts: int = 3):
    """Run work(cursor) in one transaction. Start it again after a conflict with another transaction.

    40001 (serialization failure) and 40P01 (deadlock) mean that PostgreSQL rolled the transaction back
    because of its timing, not of its contents. The whole transaction is repeated, never its last statement.
    """
    for attempt in range(1, attempts + 1):
        try:
            with connection, connection.cursor() as cursor:
                return work(cursor)
        except (errors.SerializationFailure, errors.DeadlockDetected) as exc:
            if attempt == attempts:
                raise
            print(f"Transaction conflict (SQLSTATE {exc.pgcode}), attempt {attempt + 1}/{attempts}")
            time.sleep(0.2 * attempt)


# ---------------------------------------------------------------- KNIME output contract

def csv_header_and_rows(path: Path) -> tuple[list[str], int]:
    with path.open(encoding="utf-8-sig", newline="") as source:
        reader = csv.reader(source, strict=True)
        return next(reader, []), sum(1 for row in reader if row)


def check_header(path: Path, columns: list[str], expected: frozenset) -> None:
    if len(columns) != len(set(columns)) or set(columns) != expected:
        missing, extra = sorted(expected - set(columns)), sorted(set(columns) - expected)
        raise DataContractError(f"{path}: unexpected CSV header (missing {missing}, extra {extra})")


def file_digest(path: Path) -> str:
    """SHA-256 of a CSV file. CRLF counts as LF: Git and ZIP tools change line ends, not data."""
    return hashlib.sha256(path.read_bytes().replace(b"\r\n", b"\n")).hexdigest()


def output_path(root: Path, batch: str, name: str) -> Path:
    folder = "quarantine" if name == "rejected_records.csv" else "processed"
    return root / "02_data" / folder / batch / name


def write_manifest(root: Path, batch: str, raw_sales: Path, rows: dict[str, int]) -> Path:
    """Describe the published files. load_staging refuses files that do not match this description."""
    manifest = {
        "batch": batch,
        "run_token": os.environ.get("ETL_RUN_TOKEN"),
        "produced_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "raw_sales": {"file": raw_sales.name, "sha256": file_digest(raw_sales)},
        "files": {
            name: {"rows": count, "sha256": file_digest(output_path(root, batch, name))}
            for name, count in rows.items()
        },
    }
    path = root / "02_data" / "processed" / batch / MANIFEST_NAME
    path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return path


def read_manifest(root: Path, batch: str) -> dict:
    path = root / "02_data" / "processed" / batch / MANIFEST_NAME
    if not path.exists():
        raise DataContractError(f"No {MANIFEST_NAME} for batch '{batch}': run_knime.py has not completed for it")
    manifest = json.loads(path.read_text(encoding="utf-8"))
    token = os.environ.get("ETL_RUN_TOKEN")
    if token and manifest["run_token"] != token:
        raise DataContractError(f"The KNIME outputs of '{batch}' were produced by run {manifest['run_token']}, not {token}")
    for name, expected in manifest["files"].items():
        file = output_path(root, batch, name)
        if not file.exists():
            raise DataContractError(f"KNIME output missing: {file}")
        if file_digest(file) != expected["sha256"]:
            raise DataContractError(f"{file} changed since KNIME wrote it")
    return manifest


# ---------------------------------------------------------------- failure log

def failure_category(exc: BaseException) -> str:
    if isinstance(exc, psycopg2.Error):
        return "DATA_CONTRACT" if (exc.pgcode or "").startswith("RP") else "DATABASE"
    if isinstance(exc, DataQualityError):
        return "DATA_QUALITY"
    if isinstance(exc, KnimeError):
        return "KNIME"
    if isinstance(exc, (DataContractError, csv.Error, ValueError)):
        return "DATA_CONTRACT"
    return "FILE" if isinstance(exc, OSError) else "OTHER"


def record_failure(batch: str, run_token: str, task_id: str, try_number: int, category: str,
                   exception_type: str, sqlstate: str | None, final: bool) -> None:
    """Log one failed attempt in its own transaction. The message itself stays in the task log."""
    with closing(get_pg_connection()) as conn:
        with conn, conn.cursor() as cursor:
            cursor.execute(
                "SELECT audit.record_failed_load(%s, %s, %s, %s, %s, %s, %s, %s)",
                (batch, run_token, task_id, try_number, category, exception_type, sqlstate, final),
            )


def run_task(task_id: str, batch: str, work) -> None:
    """Run a task script. On error, print it, log it in audit.failed_loads and exit with code 1."""
    try:
        work()
    except Exception as exc:  # the task boundary: every error is reported, none is hidden
        print(f"ERROR in {task_id} for batch '{batch}': {type(exc).__name__}: {exc}", file=sys.stderr)
        token = os.environ.get("ETL_RUN_TOKEN")
        try:
            record_failure(
                batch, token or f"manual-{datetime.now(timezone.utc):%Y%m%dT%H%M%S.%f}", task_id,
                int(os.environ.get("ETL_TRY_NUMBER", "1")), failure_category(exc), type(exc).__name__,
                getattr(exc, "pgcode", None),
                final=token is None,  # under Airflow, the callback knows whether retries are left
            )
        except psycopg2.Error as audit_error:
            print(f"Could not log the failure ({type(audit_error).__name__}).", file=sys.stderr)
        sys.exit(1)
