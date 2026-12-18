# Airflow Orchestration Runbook (WSL2 / Ubuntu-24.04)

The `retail_etl_pipeline` DAG ([dags/retail_etl_dag.py](dags/retail_etl_dag.py)) orchestrates the five-step pipeline:

`run_knime` → `load_staging` → `run_dq_checks` → `load_dw` → `audit_summary`

For a clean pre-demo reset, exact baseline counts, and live presentation checklist, see [DEMO_RUNBOOK.md](DEMO_RUNBOOK.md).

## 1. WSL2 Environment Setup

Because Apache Airflow runs on Linux/WSL2 while KNIME and PostgreSQL run on Windows, export `.env` and absolute `AIRFLOW_*` paths in `Ubuntu-24.04` before invoking `airflow`:

```bash
cd /mnt/d/projects/python/data_engineering/retail-data-pipeline-etl

# Activate the Linux virtual environment (prefer Linux-home venv over /mnt/d/.venv-wsl for I/O speed)
source ~/.venvs/retail-etl/bin/activate   # or: source .venv-wsl/bin/activate

# Load database & KNIME environment variables (ensure PGHOST points to the Windows host IP from WSL2)
set -a
source .env
set +a

# Export absolute Airflow paths so metadata DB and DAGs resolve reliably from any working directory
export AIRFLOW_HOME=/mnt/d/projects/python/data_engineering/retail-data-pipeline-etl/05_airflow
export AIRFLOW__CORE__DAGS_FOLDER=/mnt/d/projects/python/data_engineering/retail-data-pipeline-etl/05_airflow/dags
export AIRFLOW__DATABASE__SQL_ALCHEMY_CONN="sqlite:////mnt/d/projects/python/data_engineering/retail-data-pipeline-etl/05_airflow/airflow.db"
export AIRFLOW__CORE__LOAD_EXAMPLES=False
export PATH="$(dirname "$(which python)"):$PATH"
```

> **Note on file encodings (UTF-8 BOM):** Processed CSVs or SQL files generated on Windows may carry a UTF-8 BOM (`\xef\xbb\xbf`). Python loaders (such as [scripts/load_staging.py](scripts/load_staging.py)) and any SQL-reading helpers must open files with `encoding="utf-8-sig"` so the BOM does not break header validation or SQL parsing.

## 2. Validate & Run the DAG

Reserialize DAGs and verify there are zero import errors:

```bash
airflow dags reserialize
airflow dags list
airflow dags list-import-errors
```

Run Day 1 (initial full load) and Day 2 (incremental batch with SCD Type 1 updates and `--include-quarantine`):

```bash
# Day 1 full DAG run
airflow dags test retail_etl_pipeline 2026-01-02

# Day 2 incremental DAG run
airflow dags test retail_etl_pipeline 2026-01-03 --conf '{"batch": "day2"}'
```

Individual scripts can also be executed directly without Airflow:

```bash
python3 05_airflow/scripts/run_knime.py --batch day1
python3 05_airflow/scripts/load_staging.py --batch day1 --include-quarantine
python3 05_airflow/scripts/run_dq_checks.py --batch day1
```

## 3. Post-Load Database Views & Validation

After loading batches, apply or refresh the serving-layer views and RBAC/RLS policies from the repository root:

```powershell
psql -X -v ON_ERROR_STOP=1 -f 04_database/06_rbac_and_rls.sql
psql -X -v ON_ERROR_STOP=1 -f 04_database/05_analytics_views.sql
psql -X -v ON_ERROR_STOP=1 -f 04_database/validation_queries.sql
```

To refresh the materialized views after subsequent incremental loads:

```sql
REFRESH MATERIALIZED VIEW CONCURRENTLY analytics.mv_monthly_summary;
REFRESH MATERIALIZED VIEW CONCURRENTLY analytics.mv_pareto_products;
REFRESH MATERIALIZED VIEW CONCURRENTLY analytics.mv_product_health_score;
REFRESH MATERIALIZED VIEW CONCURRENTLY analytics.mv_store_health_score;
```
