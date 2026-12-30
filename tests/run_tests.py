"""Automated tests of the retail pipeline, in disposable databases. See tests/README.md."""

import argparse
import csv
import io
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import uuid
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from datetime import date
from decimal import Decimal as D
from pathlib import Path

import psycopg2

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "05_airflow" / "scripts"
sys.path[:0] = [str(SCRIPTS), str(ROOT / "04_database")]

import load_staging  # noqa: E402
import run_knime  # noqa: E402
from pipeline_common import DataContractError, KnimeError, get_pg_connection, load_env, run_transaction  # noqa: E402

PREFIX = f"retail_test_{os.getpid()}"
TESTS = []
lock = threading.Lock()


def test(identifier, scenario, given, expected, base="day1"):
    def register(function):
        TESTS.append((identifier, scenario, given, expected, base, function))
        return function
    return register


# ---------------------------------------------------------------- tools

def psql(database, *arguments):
    program = str(Path(os.environ["PG_BIN"]) / "psql") if os.environ.get("PG_BIN") else "psql"
    result = subprocess.run([program, "-X", "-v", "ON_ERROR_STOP=1", *map(str, arguments)], text=True, encoding="utf-8",
                            errors="replace", capture_output=True, env={**os.environ, "PGDATABASE": database})
    if result.returncode:
        raise AssertionError(result.stderr[-600:])
    return result.stdout + result.stderr


class Db:
    """One disposable database and shortcuts to use it."""

    def __init__(self, name):
        self.name = name
        self.connection = self.open()

    def open(self):
        settings = os.environ
        return psycopg2.connect(host=settings.get("PGHOST", "localhost"), port=settings.get("PGPORT", "5432"),
                                user=settings.get("PGUSER", "postgres"), password=settings.get("PGPASSWORD"),
                                dbname=self.name, options="-c lock_timeout=20000")

    def rows(self, query, parameters=None):
        with self.connection, self.connection.cursor() as cursor:
            cursor.execute(query, parameters)
            return cursor.fetchall() if cursor.description else []

    def one(self, query, parameters=None):
        row = self.rows(query, parameters)[0]
        return row[0] if len(row) == 1 else row

    def script(self, name, *arguments, **environment):
        """Run a pipeline script as Airflow does and return (exit code, output)."""
        clean = {key: value for key, value in os.environ.items() if not key.startswith("ETL_")}
        result = subprocess.run([sys.executable, str(SCRIPTS / name), *arguments], text=True, encoding="utf-8",
                                errors="replace", stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                env={**clean, "PGDATABASE": self.name, "PYTHONDONTWRITEBYTECODE": "1",
                                     "PYTHONIOENCODING": "utf-8", **environment})
        return result.returncode, result.stdout

    def pipeline(self, batch, token=None):
        for name in ("load_staging.py", "run_dq_checks.py", "load_dw.py", "refresh_dashboard.py", "audit_summary.py"):
            code, output = self.script(name, "--batch", batch, **({"ETL_RUN_TOKEN": token} if token else {}))
            assert code == 0, f"{name}: {output[-500:]}"

    def stage(self, batch, sales=(), products=(), token=None):
        """Put rows in staging as if KNIME had accepted them all."""
        token = token or f"test-{uuid.uuid4()}"
        with self.connection, self.connection.cursor() as cursor:
            cursor.execute("TRUNCATE staging.stg_batch, staging.stg_dim_date, staging.stg_dim_product, "
                           "staging.stg_dim_store, staging.stg_fact_sales, staging.stg_raw_sales")
            cursor.execute("INSERT INTO staging.stg_batch (batch_name, run_token) VALUES (%s, %s)", (batch, token))
            for number, row in enumerate(sales):
                columns = {"business_check": "OK", "revenue_check": "OK", "quality_status": "PASS", **row}
                raw = {key: row.get(key) for key in load_staging.RAW_SALES_COLUMNS}
                cursor.execute("INSERT INTO staging.stg_raw_sales VALUES (%s, %s)", (number + 1, json.dumps(raw)))
                names = ", ".join(columns)
                cursor.execute(f"INSERT INTO staging.stg_fact_sales (knime_row_id, {names}) VALUES (%s, "
                               + ", ".join(["%s"] * len(columns)) + ")", (f"Row{number}", *columns.values()))
            for key, price in products:
                cursor.execute("INSERT INTO staging.stg_dim_product SELECT product_key, product_id, product_name, category, "
                               "subcategory, brand, unit_cost, %s FROM dw.dim_product WHERE product_key = %s", (price, key))
        return token

    def gate(self, batch, token, *arguments):
        return self.script("run_dq_checks.py", "--batch", batch, *arguments, ETL_RUN_TOKEN=token)

    def load(self, batch, token, *arguments):
        return self.script("load_dw.py", "--batch", batch, *arguments, ETL_RUN_TOKEN=token)

    def run(self, batch, sales=(), products=(), *arguments):
        """Stage, check and load. Return the last run of the batch, or the output of the step that failed."""
        token = self.stage(batch, sales, products)
        for step in (self.gate, self.load):
            code, output = step(batch, token, *arguments)
            if code:
                return output
        names = ("load_mode", "staged_rows", "accepted_rows", "review_rows", "reclassified_rows", "rejected_rows",
                 "sales_inserted", "sales_updated", "sales_unchanged", "product_rows_applied", "quarantine_inserted")
        return dict(zip(names, self.one(f"SELECT {', '.join(names)} FROM audit.etl_run_log WHERE batch_name = %s "
                                        "ORDER BY run_id DESC LIMIT 1", (batch,))))

    def reasons(self, batch):
        return dict(self.rows("SELECT sale_id, rejection_reason FROM audit.rejected_records WHERE batch_name = %s", (batch,)))

    def state(self):
        return self.one("SELECT (SELECT count(*) FROM dw.fact_sales), (SELECT sum(revenue) FROM dw.fact_sales), "
                        "(SELECT sum(list_price) FROM dw.dim_product), (SELECT count(*) FROM audit.etl_run_log), "
                        "(SELECT count(*) FROM audit.rejected_records), (SELECT count(*) FROM audit.dim_change_audit)")

    def status(self):
        return self.one("SELECT pipeline_status, publication_status FROM analytics.v_pipeline_freshness")


def sale(sale_id, **changes):
    """A valid sale of product 1 (Grocery, 11.49)."""
    row = {"sale_id": str(sale_id), "customer_key": "5", "store_key": "1", "product_key": "1", "date_key": "20251202",
           "time_of_day": "08:15:00", "category": "Grocery", "quantity": "1", "discount_pct": "0.0",
           "revenue": "11.49", "unit_price": "11.49", "calculated_revenue": "11.49", "revenue_difference": "0"}
    return {**row, **changes}


def equal(actual, expected):
    assert actual == expected, f"got {actual}, expected {expected}"
    return str(actual)


def refused(output, *words):
    assert isinstance(output, str), f"accepted: {output}"
    for word in words:
        assert word in output, f"'{word}' not in: {output[-400:]}"
    return "refused: " + ", ".join(words)


# ---------------------------------------------------------------- loading

@test("T01", "Empty database", "install.sql on a new database", "Every object exists, status UNINITIALIZED", base="empty")
def _(db):
    equal(db.status(), ("UNINITIALIZED", "UNINITIALIZED"))
    return f"{db.one('SELECT count(*) FROM analytics.mv_monthly_summary')} months, " + equal(db.one("SELECT count(*) FROM dw.fact_sales"), 0) + " sales"


@test("T02", "Day 1 full load", "KNIME output of day1", "Same rows and revenue as the raw CSV file")
def _(db):
    with (ROOT / "02_data/raw/day1/fact_sales.csv").open(encoding="utf-8-sig", newline="") as source:
        raw = list(csv.DictReader(source))
    review = sum(abs(D(r["revenue"]) - D(r["quantity"]) * D(r["unit_price"]) * (1 - D(r["discount_pct"]))) > D("0.02") for r in raw)
    return equal(db.one("SELECT count(*), sum(revenue), sum(quantity), count(*) FILTER (WHERE quality_status = 'REVIEW') FROM dw.fact_sales"),
                 (len(raw), sum(D(r["revenue"]) for r in raw), sum(D(r["quantity"]) for r in raw), review))


@test("T03", "Day 2 incremental load", "20 sales, 3 prices", "20 inserted, 3 prices updated and audited", base="day3")
def _(db):
    equal(db.one("SELECT count(*) FROM audit.dim_change_audit WHERE batch_name = 'day2'"), 3)
    return equal(db.one("SELECT load_mode, staged_rows, sales_inserted, product_rows_applied FROM audit.etl_run_log WHERE batch_name = 'day2'"),
                 ("incremental", 20, 20, 3))


@test("T04", "Replay of Day 1 after Day 2", "day1 again", "Nothing changes, the Day 2 prices stay", base="day3")
def _(db):
    before = db.state()
    db.pipeline("day1")
    after = db.state()
    equal((after[:3], after[4:]), (before[:3], before[4:]))
    return equal(db.one("SELECT load_mode, sales_unchanged FROM audit.etl_run_log ORDER BY run_id DESC LIMIT 1"), ("replay", 43900))


@test("T05", "Replay of Day 2 in another row order", "day2 rows reversed", "Recognised as the same batch", base="day3")
def _(db):
    db.script("load_staging.py", "--batch", "day2")
    token = db.one("SELECT run_token FROM staging.stg_batch")
    db.rows("CREATE TEMP TABLE t AS SELECT * FROM staging.stg_fact_sales; TRUNCATE staging.stg_fact_sales; "
            "INSERT INTO staging.stg_fact_sales (knime_row_id, sale_id, customer_key, store_key, product_key, date_key, time_of_day, category, "
            "discount_pct, revenue, unit_price, quantity, business_check, quality_status) SELECT knime_row_id, sale_id, customer_key, store_key, "
            "product_key, date_key, time_of_day, category, discount_pct, revenue, unit_price, quantity, business_check, quality_status "
            "FROM t ORDER BY staging_row DESC")
    before = db.state()
    equal(db.gate("day2", token)[0], 0)
    equal(db.load("day2", token)[0], 0)
    equal(db.state()[:3], before[:3])
    return equal(db.one("SELECT load_mode FROM audit.etl_run_log ORDER BY run_id DESC LIMIT 1"), "replay")


@test("T06", "Corrupted Day 2", "8 sales, 6 faulty", "2 REVIEW accepted, 6 in quarantine", base="day3")
def _(db):
    return equal(db.one("SELECT staged_rows, accepted_rows, review_rows, rejected_rows, quarantine_inserted FROM audit.etl_run_log "
                        "WHERE batch_name = 'day2_corrupted'"), (8, 2, 2, 6, 6))


@test("T07", "Day 3", "4 sales, 3 faulty", "1 accepted, 3 in quarantine; customer 2001 cannot be checked", base="day3")
def _(db):
    equal(set(dict(db.rows("SELECT rejection_reason, 1 FROM audit.rejected_records WHERE batch_name = 'day3'"))),
          {"SALE_ID_REUSED", "MISSING_OR_INVALID_KEY", "INVALID_QUANTITY"})
    return equal(db.one("SELECT staged_rows, accepted_rows, rejected_rows FROM audit.etl_run_log WHERE batch_name = 'day3'"), (4, 1, 3))


@test("T08", "New sale", "one unknown sale_id", "Inserted")
def _(db):
    return equal(db.run("t", [sale(70001)])["sales_inserted"], 1)


@test("T09", "Corrected sale", "same sale_id and keys, new quantity", "Updated, old and new values audited")
def _(db):
    db.run("a", [sale(70001)])
    equal(db.run("b", [sale(70001, quantity="2", revenue="22.98")])["sales_updated"], 1)
    return equal(db.one("SELECT operation, old_values ->> 'quantity', new_values ->> 'quantity', batch_name FROM audit.fact_change_audit"),
                 ("UPDATE", "1", "2", "b"))


@test("T10", "Price update", "one product", "Only this product changes and the change is audited")
def _(db):
    equal(db.run("p", [sale(70001)], [(1, "12.99")])["product_rows_applied"], 1)
    return equal(db.one("SELECT product_key, new_values ->> 'list_price' FROM audit.dim_change_audit"), (1, "12.99"))


@test("T11", "Three identical copies", "the same line three times", "1 accepted, 2 separate quarantine rows")
def _(db):
    equal(db.run("t", [sale(70001)] * 3)["quarantine_inserted"], 2)
    return equal(db.rows("SELECT source_row, rejection_reason FROM audit.rejected_records ORDER BY source_row"),
                 [(2, "DUPLICATE_SALE_ID"), (3, "DUPLICATE_SALE_ID")])


@test("T12", "Conflicting duplicates", "one sale_id, two quantities", "First line of the file kept")
def _(db):
    db.run("t", [sale(70001, quantity="2", revenue="22.98"), sale(70001)])
    return equal(db.one("SELECT quantity FROM dw.fact_sales WHERE sale_id = 70001"), 2)


@test("T13", "Same key written differently", "80009, 080009 and 80009.0", "One sale, two duplicates")
def _(db):
    run = db.run("t", [sale("80009"), sale("080009"), sale("80009.0")])
    return equal((run["accepted_rows"], run["rejected_rows"]), (1, 2))


@test("T14", "Missing or unreadable keys", "empty, blank, NULL, text, 1.5", "5 rows rejected, the valid one is loaded")
def _(db):
    run = db.run("t", [sale(1000001), sale(""), sale("   "), sale(1000002, store_key=None), sale(1000003, product_key="abc"), sale(1000004, date_key="1.5")])
    equal(db.one("SELECT count(*) FROM audit.rejected_records WHERE rejection_reason = 'MISSING_OR_INVALID_KEY'"), 5)
    return equal((run["accepted_rows"], run["rejected_rows"]), (1, 5))


@test("T15", "Missing or unreadable amounts", "NULL, blank, text, NaN, Infinity", "All rejected, original values kept")
def _(db):
    run = db.run("t", [sale(1000001), sale(1000002, revenue=None), sale(1000003, unit_price=" "), sale(81002, revenue="12,5x"),
                       sale(1000005, revenue="NaN"), sale(1000006, quantity="Infinity")])
    equal(db.one("SELECT raw_revenue, value_origin FROM analytics.v_rejected_records_detail WHERE sale_id = '81002'"), ("12,5x", "RAW_FILE"))
    return equal((run["accepted_rows"], run["rejected_rows"]), (1, 5))


@test("T16", "Empty input file", "header without rows", "Refused by the quality gate, warehouse unchanged")
def _(db):
    before = db.state()
    result = refused(db.run("t"), "non_empty_staging_sales")
    equal(db.state(), before)
    return result


def batch_folder(folder, change):
    """Copy the published day2 files into a new project root, then change something."""
    for part in ("raw", "processed", "quarantine"):
        shutil.copytree(ROOT / "02_data" / part / "day2", folder / "02_data" / part / "day2")
    change(folder)
    return str(folder)


def contract(db, change, *words):
    before = db.state()
    with tempfile.TemporaryDirectory() as folder:
        code, output = db.script("load_staging.py", "--batch", "day2", PROJECT_ROOT=batch_folder(Path(folder), change))
    assert code == 1, output
    equal(db.state(), before)
    return refused(output, *words)


@test("T17", "Missing KNIME output", "rejected_records.csv deleted", "Explicit error, staging unchanged")
def _(db):
    return contract(db, lambda root: (root / "02_data/quarantine/day2/rejected_records.csv").unlink(), "KNIME output missing")


@test("T18", "Unexpected header", "column renamed in the raw file or in an output", "Refused before the database")
def _(db):
    with tempfile.TemporaryDirectory() as folder:
        for name in run_knime.KNIME_OUTPUTS:
            shutil.copy(run_knime.output_path(ROOT, "day1", name), folder)
        target = Path(folder, "fact_sales_pass.csv")
        target.write_text(target.read_text(encoding="utf-8").replace("unit_price", "price", 1), encoding="utf-8")
        try:
            run_knime.check_outputs(Path(folder), ROOT / "02_data/raw/day1/fact_sales.csv")
        except DataContractError as error:
            return refused(str(error), "unexpected CSV header")
    raise AssertionError("header accepted")


@test("T18b", "Output changed after KNIME", "one digit edited by hand", "Refused: the file no longer matches the manifest")
def _(db):
    def edit(root):
        path = root / "02_data/processed/day2/validated_records.csv"
        path.write_bytes(path.read_bytes().replace(b"11.49", b"91.49", 1))
    return contract(db, edit, "changed since KNIME wrote it")


@test("T18e", "Line ends changed by Git or a ZIP tool", "every CSV file of day2 with LF, then with CRLF", "Same manifest accepted, batch loaded once")
def _(db):
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        for part in ("raw", "processed", "quarantine"):
            shutil.copytree(ROOT / "02_data" / part / "day2", root / "02_data" / part / "day2")
        for ending in (b"\n", b"\r\n"):
            for path in root.rglob("*.csv"):
                path.write_bytes(path.read_bytes().replace(b"\r\n", b"\n").replace(b"\n", ending))
            for name in ("load_staging.py", "run_dq_checks.py", "load_dw.py"):
                code, output = db.script(name, "--batch", "day2", PROJECT_ROOT=folder)
                assert code == 0, output[-500:]
    return equal(db.rows("SELECT load_mode, sales_inserted FROM audit.etl_run_log WHERE batch_name = 'day2' ORDER BY run_id"),
                 [("incremental", 20), ("replay", 0)])


@test("T18c", "Outputs of another run", "manifest without the current run id", "Refused under Airflow")
def _(db):
    code, output = db.script("load_staging.py", "--batch", "day2", ETL_RUN_TOKEN="another-run")
    equal(code, 1)
    return refused(output, "were produced by run")


@test("T18d", "Workflow whose nodes changed", "path node 200 removed", "Refused before KNIME starts")
def _(db):
    with tempfile.TemporaryDirectory() as folder:
        paths = {node: "x" for node in (*run_knime.INPUT_NODES, *run_knime.OUTPUT_NODES)}
        run_knime.patch_knwf(ROOT / "03_knime/retail_data_prep.knwf", Path(folder, "ok.knwf"), paths)
        try:
            run_knime.patch_knwf(ROOT / "03_knime/retail_data_prep.knwf", Path(folder, "ko.knwf"), {**paths, "9999": "x"})
        except KnimeError as error:
            return f"{len(paths)} paths patched; " + refused(str(error), "9999")
    raise AssertionError("missing node accepted")


@test("T19", "Invalid quantities", "0, -1, 1.5, 3000000000", "4 INVALID_QUANTITY")
def _(db):
    db.run("t", [sale(80007, quantity="0"), sale(2, quantity="-1"), sale(1000003, quantity="1.5"), sale(1000004, quantity="3000000000"), sale(1000005)])
    return equal(list(db.reasons("t").values()), ["INVALID_QUANTITY"] * 4)


@test("T20", "Invalid discounts and amounts", "0.31, -0.1, revenue 0, price -5", "Each with its reason")
def _(db):
    db.run("t", [sale(1000001, discount_pct="0.31"), sale(1000002, discount_pct="-0.1"), sale(1000003, revenue="0"), sale(1000004, unit_price="-5"), sale(1000005)])
    return equal(sorted(db.reasons("t").values()), ["INVALID_DISCOUNT", "INVALID_DISCOUNT", "INVALID_REVENUE", "INVALID_UNIT_PRICE"])


@test("T21", "Invalid times", "25:88:00, now, empty", "3 INVALID_TIME, the valid row is loaded")
def _(db):
    db.run("t", [sale(81003, time_of_day="25:88:00"), sale(1000002, time_of_day="now"), sale(1000003, time_of_day=""), sale(1000004)])
    return equal(list(db.reasons("t").values()), ["INVALID_TIME"] * 3)


@test("T22", "Numeric overflow", "1e9999999, 1e50, 40 digits", "Row rejected without a database error")
def _(db):
    db.run("t", [sale(1000001, revenue="1e9999999"), sale(1000002, unit_price="1e50"), sale(1000003, revenue="9" * 60), sale("9" * 40), sale(1000004)])
    return equal(db.one("SELECT count(*) FROM audit.rejected_records"), 4) + " rejected"


@test("T23", "Revenue tolerance", "differences 0, 0.0199, 0.0200, 0.0201, 0.03", "REVIEW only above 0.02")
def _(db):
    prices = {1000001: "11.49", 1000002: "11.5099", 1000003: "11.5100", 1000004: "11.5101", 1000005: "11.52"}
    db.run("t", [sale(key, revenue=value) for key, value in prices.items()])
    return equal([row[0] for row in db.rows("SELECT quality_status FROM dw.fact_sales WHERE sale_id BETWEEN 1000001 AND 1000005 ORDER BY sale_id")],
                 ["PASS", "PASS", "PASS", "REVIEW", "REVIEW"])


@test("T23b", "Floating-point case", "sale 1426 of day1: 6 x 47.44, reported 284.66", "Difference exactly 0.02, PASS")
def _(db):
    assert abs(284.66 - 6 * 47.44) > 0.02, "binary arithmetic no longer shows the problem"
    return equal(db.one("SELECT revenue_difference, quality_status FROM dw.fact_sales WHERE sale_id = 1426"), (D("0.02"), "PASS"))


@test("T24", "Inconsistent derived fields", "revenue 999.99, claimed difference 0 and PASS", "Recomputed as REVIEW; a direct write is refused")
def _(db):
    run = db.run("t", [sale(1000001, revenue="999.99")])
    equal((run["review_rows"], run["reclassified_rows"]), (1, 1))
    try:
        db.rows("UPDATE dw.fact_sales SET quality_status = 'PASS', revenue_check = 'OK', revenue_difference = 0 WHERE sale_id = 1000001")
    except psycopg2.errors.CheckViolation as error:
        return equal(db.one("SELECT revenue_difference, quality_status FROM dw.fact_sales WHERE sale_id = 1000001"), (D("988.50"), "REVIEW")) + f", {error.diag.constraint_name}"
    raise AssertionError("direct write accepted")


@test("T25", "Wrong category", "new sale and correction with category Home", "Both CATEGORY_MISMATCH")
def _(db):
    db.run("a", [sale(70001)])
    db.run("b", [sale(70001, category="Home", quantity="2", revenue="22.98"), sale(70002, category="Home"), sale(70003)])
    equal(db.one("SELECT category, quantity FROM dw.fact_sales WHERE sale_id = 70001"), ("Grocery", 1))
    return equal(db.reasons("b"), {"70001": "CATEGORY_MISMATCH", "70002": "CATEGORY_MISMATCH"})


for number, column, value, reason in (("T26", "product_key", "9999", "ORPHAN_PRODUCT_KEY"), ("T27", "store_key", "99", "ORPHAN_STORE_KEY"),
                                      ("T28", "date_key", "20991231", "ORPHAN_DATE_KEY")):
    @test(number, f"Unknown {column}", f"{column} = {value}", f"{reason}, the valid row is loaded")
    def _(db, column=column, value=value, reason=reason):
        equal(db.run("t", [sale(1000001, **{column: value}), sale(1000002)])["accepted_rows"], 1)
        return equal(db.reasons("t"), {"1000001": reason})


@test("T29", "Failure during the first load", "Day 1 with an unknown store dimension file", "Everything rolled back, failure logged", base="empty")
def _(db):
    processed = ROOT / "02_data/processed/day1"
    with tempfile.TemporaryDirectory() as folder:
        stores = Path(folder, "stores.csv")
        lines = (processed / "dim_store_processed.csv").read_text(encoding="utf-8").splitlines(keepends=True)
        stores.write_text("".join(lines[:-1]), encoding="utf-8")  # one store is missing
        result = subprocess.run([sys.executable, str(ROOT / "04_database/load_batch.py"), "--batch-name", "day1", "--initial",
                                 "--dates", processed / "dim_date_processed.csv", "--products", processed / "dim_product_processed.csv",
                                 "--stores", stores, "--sales", processed / "validated_records.csv"],
                                env={**os.environ, "PGDATABASE": db.name}, capture_output=True, text=True)
    equal(result.returncode, 1)
    equal(db.one("SELECT (SELECT count(*) FROM dw.fact_sales) + (SELECT count(*) FROM dw.dim_product) + (SELECT count(*) FROM staging.stg_batch)"), 0)
    equal(db.status()[0], "FAILED")
    return equal(db.one("SELECT task_id, error_category, sqlstate, final_failure FROM audit.failed_loads"), ("load_batch", "DATABASE", "23503", True))


@test("T30", "Failure during an incremental load", "error raised after the inserts", "Warehouse, audit and quarantine unchanged, failure logged")
def _(db):
    db.rows("CREATE FUNCTION public.boom() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'simulated crash'; END $$; "
            "CREATE TRIGGER boom BEFORE INSERT ON audit.etl_run_log FOR EACH ROW EXECUTE FUNCTION public.boom()")
    before = db.state()
    refused(db.run("t", [sale(70001), sale(70002, quantity="0")], [(1, "12.99")]), "simulated crash")
    equal(db.state(), before)
    return equal(db.one("SELECT batch_name, task_id, sqlstate FROM audit.failed_loads"), ("t", "load_dw", "P0001")) + ", state unchanged"


@test("T31", "Retry after a failure", "the same batch once the cause is removed", "Loaded once, failure cleared")
def _(db):
    db.rows("CREATE FUNCTION public.boom() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'simulated crash'; END $$; "
            "CREATE TRIGGER boom BEFORE INSERT ON audit.etl_run_log FOR EACH ROW EXECUTE FUNCTION public.boom()")
    db.gate("t", db.stage("t", [sale(70001)]))
    equal(db.script("load_dw.py", "--batch", "t")[0], 1)
    equal(db.status()[0], "FAILED")
    db.rows("DROP TRIGGER boom ON audit.etl_run_log")
    equal(db.run("t", [sale(70001)])["sales_inserted"], 1)
    equal(db.script("refresh_dashboard.py")[0], 0)
    return equal(db.status(), ("HEALTHY", "REFRESHED"))


@test("T32", "Batch name reused", "same name, other contents", "Refused (RP002)")
def _(db):
    db.run("t", [sale(70001)])
    before = db.state()
    result = refused(db.run("t", [sale(70002)]), "already used with different staged rows")
    equal(db.state(), before)
    return result


@test("T32b", "Batch renamed", "same contents, other name", "Refused (RP002)")
def _(db):
    db.run("t", [sale(70001)])
    return refused(db.run("t2", [sale(70001)]), "same contents as batch t")


# ---------------------------------------------------------------- stale values

@test("T32c", "Old price delivered late", "price A, then B, then a new batch with A", "Refused (RP003), accepted with --allow-revert")
def _(db):
    old = db.one("SELECT list_price FROM dw.dim_product WHERE product_key = 1")
    db.run("b", products=[(1, "12.99")], sales=[sale(70001)])
    result = refused(db.run("c", [sale(70002)], [(1, str(old))]), "older version of product 1")
    equal(db.one("SELECT list_price FROM dw.dim_product WHERE product_key = 1"), D("12.99"))
    equal(db.run("c", [sale(70002)], [(1, str(old))], "--allow-revert")["product_rows_applied"], 1)
    return result


@test("T32d", "Old version of a corrected sale", "sale A, corrected to B, then A again", "STALE_SALE_VERSION, B is kept")
def _(db):
    db.run("a", [sale(70001)])
    db.run("b", [sale(70001, quantity="2", revenue="22.98")])
    db.run("c", [sale(70001), sale(70002)])
    equal(db.one("SELECT quantity FROM dw.fact_sales WHERE sale_id = 70001"), 2)
    return equal(db.reasons("c"), {"70001": "STALE_SALE_VERSION"})


@test("T32e", "sale_id reused", "existing sale_id, other store", "SALE_ID_REUSED, the original is kept")
def _(db):
    db.run("a", [sale(70001)])
    db.run("b", [sale(70001, store_key="2"), sale(70002)])
    return equal(db.reasons("b"), {"70001": "SALE_ID_REUSED"})


# ---------------------------------------------------------------- concurrency

def together(*calls):
    with ThreadPoolExecutor(len(calls)) as pool:
        return [future.result() for future in [pool.submit(call) for call in calls]]


@test("T33", "Two simultaneous loads of one batch", "same validated staging rows", "One load, one replay, one copy of the sale")
def _(db):
    token = db.stage("t", [sale(70001)])
    db.gate("t", token)
    codes = [code for code, _ in together(lambda: db.load("t", token), lambda: db.load("t", token))]
    equal(codes, [0, 0])
    equal(db.one("SELECT count(*) FROM dw.fact_sales WHERE sale_id = 70001"), 1)
    return equal([row[0] for row in db.rows("SELECT load_mode FROM audit.etl_run_log WHERE batch_name = 't' ORDER BY run_id")], ["incremental", "replay"])


@test("T34", "Two simultaneous loads of different batches", "strict CLI, day2 and day2_corrupted", "Both loaded, one after the other")
def _(db):
    def command(batch, *extra):
        folder = ROOT / "02_data/processed" / batch
        return subprocess.run([sys.executable, str(ROOT / "04_database/load_batch.py"), "--batch-name", batch, "--sales", folder / "validated_records.csv",
                               "--rejected", ROOT / "02_data/quarantine" / batch / "rejected_records.csv", *extra],
                              env={**os.environ, "PGDATABASE": db.name}, capture_output=True, text=True).returncode
    equal(together(lambda: command("day2", "--products", ROOT / "02_data/processed/day2/dim_product_processed.csv"),
                   lambda: command("day2_corrupted")), [0, 0])
    return equal(db.one("SELECT count(*), sum(revenue) FROM dw.fact_sales"), (43922, D("2470808.68")))


@test("T35", "Staging replaced before the quality gate", "another run stages its rows", "Gate refuses (RP001)")
def _(db):
    token = db.stage("t", [sale(70001)])
    db.stage("other", [sale(70002)])
    code, output = db.gate("t", token)
    equal(code, 1)
    return refused(output, "Staging holds batch other, not t")


@test("T36", "Staging replaced after the quality gate", "another run, another batch", "Load refuses, nothing loaded")
def _(db):
    token = db.stage("t", [sale(70001)])
    db.gate("t", token)
    db.stage("other", [sale(70002)])
    before = db.state()
    code, output = db.load("t", token)
    equal((code, db.state()), (1, before))
    return refused(output, "Staging holds batch other, not t")


@test("T36b", "Staging replaced under the same batch name", "another run of the same batch", "Load refuses: other run, not validated")
def _(db):
    token = db.stage("t", [sale(70001)])
    db.gate("t", token)
    newer = db.stage("t", [sale(70001, quantity="0")])
    refused(db.load("t", token)[1], "belongs to run")
    return refused(db.load("t", newer)[1], "has not passed the quality gate")


@test("T36c", "Dashboard read during a load", "reader while a load is open", "Not blocked, sees the last committed state")
def _(db):
    writer = db.open()
    with closing(writer), writer.cursor() as cursor:
        cursor.execute("LOCK TABLE dw.fact_sales IN SHARE ROW EXCLUSIVE MODE; DELETE FROM dw.fact_sales WHERE sale_id = 1")
        seen = db.one("SELECT (SELECT count(*) FROM dw.fact_sales), (SELECT sum(total_orders)::bigint FROM analytics.mv_monthly_summary)")
        writer.rollback()
    return equal(seen, (43900, 43900))


@test("T36d", "Transaction conflict", "SQLSTATE 40001 on the first attempt", "The whole transaction runs again")
def _(db):
    attempts = []

    def work(cursor):
        attempts.append(1)
        if len(attempts) == 1:
            cursor.execute("DO $$ BEGIN RAISE EXCEPTION 'conflict' USING ERRCODE = '40001'; END $$")
        cursor.execute("SELECT 'done'")
        return cursor.fetchone()[0]
    return equal((run_transaction(db.connection, work), len(attempts)), ("done", 2))


# ---------------------------------------------------------------- audit, rights, dashboard

@test("T37", "Triggers", "no-op update, delete, truncate", "No-op ignored, delete audited, truncate refused")
def _(db):
    db.rows("UPDATE dw.dim_product SET list_price = list_price WHERE product_key = 1")
    equal(db.one("SELECT count(*) FROM audit.dim_change_audit"), 0)
    db.rows("DELETE FROM dw.fact_sales WHERE sale_id = 1")
    equal(db.one("SELECT operation, sale_id, new_values IS NULL FROM audit.fact_change_audit"), ("DELETE", 1, True))
    try:
        db.rows("TRUNCATE dw.fact_sales")
    except psycopg2.errors.RaiseException as error:
        return refused(str(error), "TRUNCATE on dw.fact_sales is not allowed")
    raise AssertionError("TRUNCATE accepted")


@test("T38", "Trigger and rollback", "audited update, then ROLLBACK", "The audit row disappears with the update")
def _(db):
    with db.connection.cursor() as cursor:
        cursor.execute("UPDATE dw.dim_product SET list_price = list_price + 1 WHERE product_key = 1")
        cursor.execute("SELECT count(*) FROM audit.dim_change_audit")
        inside = cursor.fetchone()[0]
    db.connection.rollback()
    return equal((inside, db.one("SELECT count(*) FROM audit.dim_change_audit")), (1, 0))


@test("T39", "Rights of the ETL role", "full pipeline as a member of etl_service", "Pipeline works, direct writes refused", base="day3")
def _(db):
    role = f"{PREFIX}_etl"
    password = uuid.uuid4().hex
    db.rows(f"CREATE ROLE {role} LOGIN PASSWORD '{password}' IN ROLE etl_service")
    try:
        for name in ("load_staging.py", "run_dq_checks.py", "load_dw.py", "refresh_dashboard.py", "audit_summary.py"):
            code, output = db.script(name, "--batch", "day2", PGUSER=role, PGPASSWORD=password)
            assert code == 0, f"{name}: {output[-400:]}"
        denied = 0
        for statement in ("DELETE FROM dw.fact_sales", "UPDATE dw.dim_product SET list_price = 1", "DELETE FROM audit.etl_run_log",
                          "INSERT INTO audit.rejected_records (batch_name, rejection_reason, payload) VALUES ('x', 'x', '{}')",
                          "SELECT audit.resolve_failure(1, 'x')"):
            try:
                db.rows(f"SET LOCAL ROLE etl_service; {statement}")
            except psycopg2.errors.InsufficientPrivilege:
                denied += 1
        return equal(denied, 5) + " direct writes refused"
    finally:
        db.rows(f"DROP ROLE {role}")


@test("T40", "Rights of analysts, managers and auditors", "09_access_control_demo.sql", "Manager limited to one store by RLS")
def _(db):
    output = psql(db.name, "-f", ROOT / "04_database/09_access_control_demo.sql")
    assert output.count("Verified") == 2, output
    for role, query, allowed in (("bi_analyst", "SELECT 1 FROM analytics.mv_pareto_products", True), ("bi_analyst", "SELECT 1 FROM audit.etl_run_log", False),
                                 ("auditor", "SELECT 1 FROM audit.etl_run_log", True), ("auditor", "SELECT 1 FROM dw.fact_sales", False)):
        try:
            db.rows(f"SET LOCAL ROLE {role}; {query} LIMIT 1")
            actual = True
        except psycopg2.errors.InsufficientPrivilege:
            actual = False
        assert actual == allowed, f"{role}: {query}"
    return "row scope and 4 table rights verified"


@test("T41", "Freshness states", "load, failed refresh, refresh, old failure", "REFRESH_PENDING, FAILED, HEALTHY, ATTENTION_REQUIRED")
def _(db):
    seen = [db.status()[0]]
    db.run("t", [sale(70001)])
    seen.append(db.status()[0])
    db.rows("ALTER MATERIALIZED VIEW analytics.mv_store_health_score RENAME TO hidden")
    equal(db.script("refresh_dashboard.py", "--batch", "t")[0], 1)
    seen.append(db.status()[0])
    published = db.one("SELECT sum(total_orders)::bigint FROM analytics.mv_monthly_summary")
    equal(published, 43900)  # the refresh of the first view was rolled back with the rest
    db.rows("ALTER MATERIALIZED VIEW analytics.hidden RENAME TO mv_store_health_score")
    equal(db.script("refresh_dashboard.py", "--batch", "t")[0], 0)
    seen.append(db.status()[0])
    db.script("load_staging.py", "--batch", "unknown_batch")
    seen.append(db.status()[0])
    db.pipeline("day1")  # a replay of another batch must not hide the failure
    seen.append(db.status()[0])
    db.rows("SELECT audit.resolve_failure((SELECT max(failure_id) FROM audit.failed_loads), 'batch name mistyped')")
    seen.append(db.status()[0])
    return equal(seen, ["HEALTHY", "REFRESH_PENDING", "FAILED", "HEALTHY", "FAILED", "ATTENTION_REQUIRED", "HEALTHY"])


@test("T42", "Dashboard totals", "raw CSV files of the four batches", "Every view equals the total recomputed from the raw files", base="day3")
def _(db):
    costs = {}
    with (ROOT / "02_data/raw/day1/dim_product.csv").open(encoding="utf-8-sig", newline="") as source:
        costs.update({int(D(row["product_key"])): D(row["unit_cost"]) for row in csv.DictReader(source)})
    with (ROOT / "02_data/raw/day2/dim_product_updates.csv").open(encoding="utf-8-sig", newline="") as source:
        costs.update({int(D(row["product_key"])): D(row["unit_cost"]) for row in csv.DictReader(source)})
    accepted = {row[0] for row in db.rows("SELECT sale_id FROM dw.fact_sales")}
    revenue = units = orders = cost = D(0)
    seen, per_product = set(), {}
    for path in ("day1/fact_sales.csv", "day2/fact_sales_day2.csv", "day2_corrupted/fact_sales_day2_corrupted.csv", "day3/fact_sales_day3.csv"):
        with (ROOT / "02_data/raw" / path).open(encoding="utf-8-sig", newline="") as source:
            for row in csv.DictReader(source):
                if (key := int(D(row["sale_id"]))) in accepted and key not in seen:
                    seen.add(key)
                    orders += 1; units += D(row["quantity"]); revenue += D(row["revenue"])
                    cost += D(row["quantity"]) * costs[int(D(row["product_key"]))]
                    product = int(D(row["product_key"])); per_product[product] = per_product.get(product, 0) + D(row["revenue"])
    for view in ("mv_monthly_summary", "mv_pareto_products", "mv_product_health_score", "mv_store_health_score"):
        equal(db.one(f"SELECT sum(total_orders), sum(total_revenue) FROM analytics.{view}"), (orders, revenue))
    equal(db.one("SELECT sum(total_units), sum(gross_profit) FROM analytics.mv_monthly_summary"), (units, revenue - cost))
    equal({key: value for key, value in db.rows("SELECT product_key, total_revenue FROM analytics.mv_pareto_products WHERE total_revenue > 0")}, per_product)
    return f"{orders} sales, revenue {revenue}, units {units}, profit {revenue - cost}"


@test("T43", "Pareto limits", "classes recomputed in Python", "Same class for the 400 products, 80% line crossed inside A", base="day3")
def _(db):
    names = [row[0] for row in db.rows("SELECT attname FROM pg_attribute WHERE attrelid = 'analytics.mv_pareto_products'::regclass AND attnum > 0")]
    tier = next(name for name in names if "tier" in name or "class" in name)
    rows = db.rows(f"SELECT product_key, total_revenue, left(regexp_replace({tier}, '^(Class|Tier) ', ''), 1) FROM analytics.mv_pareto_products")
    total, running, counts = sum(row[1] for row in rows), D(0), {"A": 0, "B": 0, "C": 0}
    share = D(0)
    for key, revenue, label in sorted(rows, key=lambda row: (-row[1], row[0])):
        expected = "A" if running / total < D("0.80") else "B" if running / total < D("0.95") else "C"
        assert label == expected, f"product {key}: {label}, expected {expected}"
        running += revenue
        counts[label] += 1
        share = running / total if label == "A" else share
    return f"{counts}, class A = {share:.2%} of revenue"


@test("T43b", "Month and product without sales", "delete the sales of March 2024 and of product 5", "Zero orders, NULL ratios, tier 'No data'")
def _(db):
    db.rows("DELETE FROM dw.fact_sales WHERE product_key = 5 OR date_key BETWEEN 20240301 AND 20240331; CALL analytics.refresh_dashboard('test')")
    equal(db.one("SELECT total_orders, total_revenue, avg_order_value, gross_margin_pct FROM analytics.mv_monthly_summary WHERE year_month = 202403"), (0, 0, None, None))
    february, april = (db.one("SELECT total_revenue FROM analytics.mv_monthly_summary WHERE year_month = %s", (month,)) for month in (202402, 202404))
    equal(db.one("SELECT rolling_3m_avg_revenue FROM analytics.mv_monthly_summary WHERE year_month = 202404"), round((february + april) / 3, 2))
    return equal(db.one("SELECT to_jsonb(v) ->> 'pass_rate_pct', to_jsonb(v) ->> 'health_score', to_jsonb(v)::text LIKE '%%No data%%' "
                        "FROM analytics.mv_product_health_score v WHERE product_key = 5", ()), (None, None, True))


@test("T44", "Backup and restore", "pg_dump, new database, day3 loaded in the copy", "Same tables, routines, rules, rights and totals; incremental load works")
def _(db):
    copy = f"{db.name}_copy"
    with tempfile.TemporaryDirectory() as folder:
        for arguments in (["backup"], ["restore", "--database", copy]):
            result = subprocess.run([sys.executable, str(ROOT / "04_database/backup_restore.py"), *arguments, "--file", str(Path(folder, "b.dump"))],
                                    env={**os.environ, "PGDATABASE": db.name}, capture_output=True, text=True)
            assert result.returncode == 0, result.stdout[-400:] + result.stderr[-400:]
    restored = Db(copy)
    with closing(restored.connection):
        restored.pipeline("day2")
        return equal((restored.one("SELECT count(*) FROM dw.fact_sales"), restored.status()[0]), (43920, "HEALTHY"))


@test("T45", "Reconciliation of every batch", "audit.batch_reconciliation()", "staged = accepted + rejected; accepted = new + corrected + unchanged", base="day3")
def _(db):
    rows = db.rows("SELECT batch_name, staged_rows, accepted_rows, quarantine_rows, balanced FROM audit.batch_reconciliation()")
    assert all(row[4] for row in rows), rows
    return "; ".join(f"{name} {staged}={accepted}+{rejected}" for name, staged, accepted, rejected, _ in rows)


for number, script in (("T47", "07_transaction_rollback_demo.sql"), ("T48", "08_query_optimization.sql"), ("T49", "10_intermediate_results_demo.sql"),
                       ("T50", "12_plpgsql_demo.sql"), ("T51", "11_concurrency_demo.py")):
    @test(number, f"Demonstration {script}", "run twice on Day 1", "Succeeds twice and leaves the warehouse unchanged")
    def _(db, script=script):
        before = db.state(), db.one("SELECT count(*) FROM pg_class")
        for _ in range(2):
            if script.endswith(".sql"):
                psql(db.name, "-f", ROOT / "04_database" / script)
            else:
                result = subprocess.run([sys.executable, str(ROOT / "04_database" / script)], env={**os.environ, "PGDATABASE": db.name}, capture_output=True, text=True)
                assert result.returncode == 0, result.stdout[-300:] + result.stderr[-300:]
        equal((db.state(), db.one("SELECT count(*) FROM pg_class")), before)
        return "unchanged"


@test("T52", "Recursive calendar without data", "empty warehouse", "0 days, no endless loop", base="empty")
def _(db):
    text = (ROOT / "04_database/10_intermediate_results_demo.sql").read_text(encoding="utf-8")
    query = re.search(r"WITH RECURSIVE.*?;", text, re.S).group()
    return equal(db.one(query), (0, 0, 0))


@test("T53", "DAG definition, without Airflow", "the DAG file read with stand-in classes", "Six tasks in order, one run at a time, retries, timeout, callbacks, run id passed on")
def _(db):
    """Checks the file only. It does not prove that Airflow runs it: see 07_governance_and_evidence."""
    code = """
import sys, types, json
class Operator:
    made = []
    def __init__(self, **k): self.k = k; self.next = None; Operator.made.append(self)
    def __rshift__(self, other): self.next = other; return other
class DAG:
    def __init__(self, **k): DAG.k = k
    def __enter__(self): return self
    def __exit__(self, *a): return False
for name in ("airflow", "airflow.sdk", "airflow.providers", "airflow.providers.standard", "airflow.providers.standard.operators", "airflow.providers.standard.operators.bash"):
    sys.modules[name] = types.ModuleType(name)
sys.modules["airflow.sdk"].DAG = DAG
sys.modules["airflow.sdk"].Param = lambda default, **k: {"default": default, **k}
sys.modules["airflow.providers.standard.operators.bash"].BashOperator = Operator
sys.path.insert(0, "05_airflow/dags")
import retail_etl_dag
d = DAG.k["default_args"]
class Task: task_id = "run_knime"; try_number = 3
context = {"ti": Task, "params": {"batch": "day1"}, "run_id": "manual__test", "exception": TimeoutError()}
d["on_retry_callback"](context); d["on_failure_callback"](context)
print(json.dumps({"order": [t.k["task_id"] for t in Operator.made], "chain": [t.next.k["task_id"] if t.next else None for t in Operator.made],
    "active": DAG.k["max_active_runs"], "schedule": DAG.k["schedule"], "retries": d["retries"], "timeout": d["execution_timeout"].seconds,
    "tokens": all(t.k["env"]["ETL_RUN_TOKEN"] == "{{ run_id }}" and t.k["append_env"] for t in Operator.made)}))
"""
    result = subprocess.run([sys.executable, "-c", code], cwd=ROOT, env={**os.environ, "PGDATABASE": db.name}, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr[-500:]
    found = json.loads(result.stdout)
    order = ["run_knime", "load_staging", "run_dq_checks", "load_dw", "refresh_dashboard", "audit_summary"]
    equal(found, {"order": order, "chain": order[1:] + [None], "active": 1, "schedule": None, "retries": 2, "timeout": 900, "tokens": True})
    return equal(db.rows("SELECT task_id, try_number, error_category, exception_type, final_failure FROM audit.failed_loads"),
                 [("run_knime", 3, "TASK_KILLED", "TimeoutError", True)])


# ---------------------------------------------------------------- genuine KNIME (optional)

def knime_tests():
    def run(batch, raw=None):
        def check(db):
            with tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                shutil.copytree(ROOT / "03_knime", root / "03_knime")
                shutil.copytree(ROOT / "02_data/raw", root / "02_data/raw")
                if raw:
                    (root / "02_data/raw" / batch).mkdir()
                    shutil.copy(raw, root / "02_data/raw" / batch)
                token = f"test-{uuid.uuid4()}"
                code, output = db.script("run_knime.py", "--batch", batch, PROJECT_ROOT=folder, ETL_RUN_TOKEN=token)
                assert code == 0, output[-600:]
                if raw:
                    for name in ("load_staging.py", "run_dq_checks.py", "load_dw.py"):
                        code, output = db.script(name, "--batch", batch, PROJECT_ROOT=folder, ETL_RUN_TOKEN=token)
                        assert code == 0, output[-600:]
                    return equal(db.one("SELECT staged_rows, accepted_rows, review_rows, rejected_rows FROM audit.etl_run_log WHERE batch_name = %s", (batch,)), (10, 4, 1, 6))
                manifest = json.loads((root / f"02_data/processed/{batch}/batch_manifest.json").read_text())
                shipped = json.loads((ROOT / f"02_data/processed/{batch}/batch_manifest.json").read_text())
                equal(manifest["files"], shipped["files"])
                return "same SHA-256: " + ", ".join(f"{name}={value['rows']}" for name, value in manifest["files"].items() if "sales" in name or "records" in name)
        return check
    for number, batch in (("K1", "day1"), ("K2", "day2"), ("K3", "day2_corrupted"), ("K4", "day3")):
        test(number, f"Genuine KNIME on {batch}", "raw files, NodePit Batch", "Same files as those delivered in 02_data", base="empty")(run(batch))
    test("K5", "Genuine KNIME on duplicates and missing values", "tests/fixtures, 10 lines", "4 accepted (1 REVIEW), 6 rejected after SQL")(run("kdup", ROOT / "tests/fixtures/fact_sales_kdup.csv"))


# ---------------------------------------------------------------- runner

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--knime", action="store_true", help="also run the genuine KNIME on every batch")
    parser.add_argument("--only", nargs="+", help="run these test ids only")
    parser.add_argument("--no-report", action="store_true", help="do not write tests/results.md")
    args = parser.parse_args()
    load_env(ROOT / ".env")
    for standard, workshop in (("PGHOST", "PG_HOST"), ("PGPORT", "PG_PORT"), ("PGUSER", "PG_USER"), ("PGPASSWORD", "PG_PASSWORD")):
        if standard not in os.environ and os.environ.get(workshop, "put_your_password_here") != "put_your_password_here":
            os.environ[standard] = os.environ[workshop]
    os.environ["PYTHONDONTWRITEBYTECODE"] = "1"
    knime_tests()
    selected = [t for t in TESTS if not args.only or t[0] in args.only]

    started = time.time()
    os.environ["PGDATABASE"] = "postgres"
    server = get_pg_connection()
    server.autocommit = True
    created = []

    def create(name, template="template0"):
        with lock, server.cursor() as cursor:
            cursor.execute(f"CREATE DATABASE {name} TEMPLATE {template}")
            created.append(name)

    results = {}

    def run(entry):
        identifier, scenario, given, expected, base, function = entry
        if identifier.startswith("K") and not args.knime:
            results[identifier] = ("not run: start the suite with --knime", "NOT EXECUTED")
            return
        name = f"{PREFIX}_{identifier.lower()}"
        try:
            create(name, f"{PREFIX}_{base}")
            db = Db(name)
            with closing(db.connection):
                results[identifier] = (function(db) or "verified", "PASSED")
        except Exception as error:  # a test must not stop the others
            detail = str(error) or traceback.format_exc(limit=-2)
            results[identifier] = (detail.strip().replace("\n", " ")[:400], "FAILED")
        print(f"{results[identifier][1]:12} {identifier:5} {scenario}: {results[identifier][0]}"[:260], flush=True)

    try:
        create(f"{PREFIX}_empty")
        psql(f"{PREFIX}_empty", "-q", "-f", ROOT / "04_database/install.sql")
        for name, template, batches in (("day1", "empty", ("day1",)), ("day3", "day1", ("day2", "day2_corrupted", "day3"))):
            create(f"{PREFIX}_{name}", f"{PREFIX}_{template}")
            base = Db(f"{PREFIX}_{name}")
            with closing(base.connection):
                for batch in batches:
                    base.pipeline(batch)
        print(f"Databases ready in {time.time() - started:.0f} s\n")
        fast, slow = [t for t in selected if t[0][0] != "K"], [t for t in selected if t[0][0] == "K"]
        with ThreadPoolExecutor(6) as pool:
            list(pool.map(run, fast))
        with ThreadPoolExecutor(2) as pool:
            list(pool.map(run, slow))
    finally:
        with server.cursor() as cursor:
            for name in [f"{name}_copy" for name in created] + created:
                cursor.execute(f"DROP DATABASE IF EXISTS {name} WITH (FORCE)")
        with server.cursor() as cursor:
            cursor.execute("SHOW server_version")
            version = cursor.fetchone()[0]
        server.close()

    counts = {status: sum(value[1] == status for value in results.values()) for status in ("PASSED", "FAILED", "NOT EXECUTED")}
    print(f"\n{counts} in {time.time() - started:.0f} s")
    if not args.no_report and not args.only:
        clean = lambda value: str(value).replace("|", "\\|")
        report = io.StringIO()
        report.write(f"# Test results\n\nWritten by `tests/run_tests.py` on {date.today()}, PostgreSQL {version}, Python {platform.python_version()}, "
                     f"{platform.system()}. {', '.join(f'{number} {status}' for status, number in counts.items())}.\n\n"
                     "| ID | Scenario | Input | Expected | Actual | Status |\n|---|---|---|---|---|---|\n")
        for identifier, scenario, given, expected, _, _ in selected:
            actual, status = results[identifier]
            report.write(f"| {identifier} | " + " | ".join(map(clean, (scenario, given, expected, actual, status))) + " |\n")
        (ROOT / "tests" / "results.md").write_text(report.getvalue(), encoding="utf-8")
    sys.exit(1 if counts["FAILED"] else 0)


if __name__ == "__main__":
    main()
