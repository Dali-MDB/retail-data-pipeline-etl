# Presentation & Live Demo Runbook (Member 3 — Airflow & Integration)

For the cleanest presentation, run a **fresh reset + single pass of `day1` and `day2` beforehand**, verify the numbers and fallback logs, and then use the live session for **clean inspection, one idempotent replay, and fast SQL governance demos**.

---

## 1. Why Pre-Reset Before the Presentation

- **Clean audit log:** Multiple practice runs leave extra replay rows in `audit.etl_run_log` and `audit.dq_checks_log`. A fresh reset gives exactly **2** runs (`day1` initial + `day2` incremental) and **16** DQ check rows (`8` `PASS` each).
- **Predictable timing:** Each full `airflow dags test` (WSL2 → Windows KNIME → PostgreSQL) takes ~1.5–2 minutes. Running both cold on stage burns 3–4 minutes and increases exposure to transient WSL2/KNIME delays.
- **Live proof without risk:** You still prove live execution during the presentation via an idempotent replay and fast PostgreSQL demos.

---

## 2. Pre-Demo Reset & Clean Baseline (Run Before Presentation)

### Step A — Reset `retail_dw` and Re-apply Schemas & RBAC (Windows PowerShell)

> Close any open `psql` / Power BI / pgAdmin connections to `retail_dw` first if `dropdb` reports active sessions.

```powershell
# From repo root: D:\projects\python\data_engineering\retail-data-pipeline-etl
$env:PGHOST = "127.0.0.1"
$env:PGPORT = "5432"
$env:PGUSER = "postgres"
$env:PGDATABASE = "postgres"

dropdb --if-exists retail_dw
createdb retail_dw

$env:PGDATABASE = "retail_dw"
Get-ChildItem 04_database/0[0-4]_*.sql | Sort-Object Name | ForEach-Object {
    psql -X -v ON_ERROR_STOP=1 -f $_.FullName
    if ($LASTEXITCODE -ne 0) { throw "Failed in $($_.Name)" }
}
psql -X -v ON_ERROR_STOP=1 -f 04_database/06_rbac_and_rls.sql
```

*(Note: `05_analytics_views.sql` populates materialized views from `dw.*`, so apply it **after** loading `day1` and `day2` below, or re-run `05_analytics_views.sql` / `REFRESH MATERIALIZED VIEW CONCURRENTLY` after loading.)*

### Step B — Run `day1` Once and `day2` Once in WSL2 (`Ubuntu-24.04`)

```bash
cd /mnt/d/projects/python/data_engineering/retail-data-pipeline-etl

source ~/.venvs/retail-etl/bin/activate
set -a
source .env
set +a

export AIRFLOW_HOME=/mnt/d/projects/python/data_engineering/retail-data-pipeline-etl/05_airflow
export AIRFLOW__CORE__DAGS_FOLDER=/mnt/d/projects/python/data_engineering/retail-data-pipeline-etl/05_airflow/dags
export AIRFLOW__DATABASE__SQL_ALCHEMY_CONN="sqlite:////mnt/d/projects/python/data_engineering/retail-data-pipeline-etl/05_airflow/airflow.db"
export AIRFLOW__CORE__LOAD_EXAMPLES=False
export PATH="$(dirname "$(which python)"):$PATH"

airflow dags reserialize

# 1. Single clean Day 1 initial run (~1.5–2 min)
airflow dags test retail_etl_pipeline 2026-01-02 | tee /tmp/demo_day1_run.log

# 2. Single clean Day 2 incremental run (~1.5–2 min)
airflow dags test retail_etl_pipeline 2026-01-03 --conf '{"batch": "day2"}' | tee /tmp/demo_day2_run.log
```

### Step C — Build / Refresh Analytics Views & Save Fallback Verification Output (Windows PowerShell)

```powershell
$env:PGHOST = "127.0.0.1"
$env:PGPORT = "5432"
$env:PGUSER = "postgres"
$env:PGDATABASE = "retail_dw"

# Create/refresh analytics.mv_* and analytics.v_* after day1 + day2 are loaded
psql -X -v ON_ERROR_STOP=1 -f 04_database/05_analytics_views.sql

# Verify warehouse & audit state (and save fallback log)
psql -X -v ON_ERROR_STOP=1 -f 04_database/validation_queries.sql | Tee-Object -FilePath $env:TEMP\demo_validation_snapshot.txt
```

### Expected Clean Baseline Counts

| Check | Expected Value |
|---|---|
| `dw.dim_date` / `dw.dim_product` / `dw.dim_store` | `731` / `400` / `20` |
| `dw.fact_sales` | `43,920` (`43,667` `PASS`, `253` `REVIEW`, `0` duplicates, `0` orphans) |
| `dw.dim_product` (`product_key` `1, 2, 3`) | `11.49`, `36.99`, `84.99` |
| `audit.dim_change_audit` | `3` rows (`day2` Type 1 price updates) |
| `audit.etl_run_log` | `2` rows (`day1` initial: `43,900` inserted; `day2` incremental: `20` inserted, `3` products) |
| `audit.dq_checks_log` | `16` rows (`day1`: `8` `PASS`; `day2`: `8` `PASS`) |
| `analytics.v_pipeline_freshness` | `latest_batch_name = 'day2'`, `pipeline_status = 'HEALTHY'` |

---

## 3. Live Presentation Flow

1. **Show the Clean Warehouse, Audit & Serving Layer First**
   ```powershell
   psql -X -f 04_database/validation_queries.sql
   psql -X -c "SELECT * FROM analytics.v_pipeline_freshness;"
   psql -X -c "SELECT batch_name, last_load_mode, total_runs, total_sales_inserted, dq_checks_total, dq_checks_passed, dq_gate_status FROM analytics.v_data_quality_summary;"
   ```
   *(Optional quick preview of `analytics.mv_monthly_summary`, `analytics.mv_pareto_products`, `analytics.mv_product_health_score`, `analytics.mv_store_health_score`.)*

2. **Run One Live Idempotent Replay (Proves Live Airflow + KNIME + Postgres Execution)**
   In WSL2 (`Ubuntu-24.04` with the environment from Step B already exported):
   ```bash
   airflow dags test retail_etl_pipeline 2026-01-03 --conf '{"batch": "day2"}'
   ```
   Then re-run in PowerShell to show `sales_inserted = 0` and `dw.fact_sales` still at `43,920`:
   ```powershell
   psql -X -c "SELECT run_id, batch_name, load_mode, product_rows_applied, sales_inserted, loaded_at FROM audit.etl_run_log ORDER BY run_id;"
   ```

3. **Run Fast Governance & Performance SQL Demos (< 1 second each)**
   ```powershell
   psql -X -v ON_ERROR_STOP=1 -f 04_database/07_transaction_rollback_demo.sql
   psql -X -v ON_ERROR_STOP=1 -f 04_database/08_query_optimization.sql
   psql -X -v ON_ERROR_STOP=1 -f 04_database/09_access_control_demo.sql
   ```

---

## 4. Fallback Packet (If Live Execution Hits Any Environment Issue)

Keep these ready before stepping up to present:
- Saved terminal logs: `/tmp/demo_day1_run.log`, `/tmp/demo_day2_run.log`, and `$env:TEMP\demo_validation_snapshot.txt`.
- Existing repo evidence: [07_governance_and_evidence/postgresql_validation.md](../07_governance_and_evidence/postgresql_validation.md), [07_governance_and_evidence/testing_evidence_knime.md](../07_governance_and_evidence/testing_evidence_knime.md), and the KNIME screenshots under [07_governance_and_evidence/screenshots/](../07_governance_and_evidence/screenshots).
