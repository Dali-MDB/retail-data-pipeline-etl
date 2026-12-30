# Airflow orchestration

DAG `retail_etl_pipeline` ([dags/retail_etl_dag.py](dags/retail_etl_dag.py)), Airflow 3.0.6 in WSL2 (Ubuntu 24.04). KNIME and PostgreSQL run on Windows.

`run_knime` → `load_staging` → `run_dq_checks` → `load_dw` → `refresh_dashboard` → `audit_summary`

| Task | Work | Stops the run when |
|---|---|---|
| `run_knime` | Runs the workflow on one batch, checks and publishes its files | KNIME fails, or a file is missing or malformed |
| `load_staging` | Replaces staging, records its owner | A file does not match the KNIME manifest |
| `run_dq_checks` | Quarantines faulty rows, then runs nine checks on the accepted ones | A check fails, or staging belongs to another run |
| `load_dw` | Loads the warehouse in one transaction | Staging changed or was not validated, batch name reused, late file |
| `refresh_dashboard` | Refreshes the four PostgreSQL views in one transaction | A view cannot be refreshed: none is published |
| `audit_summary` | Prints the audit rows of the batch | The rows do not reconcile |

The quality gate passes when no **accepted** row is faulty. A batch can pass and still have rows in quarantine.

## Settings of the DAG

| Point | Setting |
|---|---|
| Start | By hand, one run for each batch. `schedule=None`: nothing watches the folder. A cron expression can replace it for regular deliveries |
| Parameters | `batch` (letters, digits, `_`, `-`) and `allow_revert` |
| Retries | Two, one minute apart |
| Timeout | 15 minutes for each task |
| Two runs at once | The second waits, `max_active_runs=1`. This protects only the DAG. The database also checks who owns the staging rows |
| Failure log | Each failed attempt goes to `audit.failed_loads` with batch, run, task, attempt, kind of error and SQLSTATE if there is one. A task killed by its timeout is logged by the callback. If Airflow stops the task process before the callback, only the Airflow log keeps the attempt: seen once in our tests |

The six tasks are separate transactions. If a task fails, the ones before it are already committed. Starting the batch again is safe: a batch already loaded is recognised and adds nothing.

## Install

One time, in WSL2, from the project folder.

```bash
python3.12 -m venv ~/.venvs/retail-etl
source ~/.venvs/retail-etl/bin/activate
pip install -r requirements.txt --constraint https://raw.githubusercontent.com/apache/airflow/constraints-3.0.6/constraints-3.12.txt
cp .env.example .env    # then fill it in; PG_HOST is the Windows host
```

In each new terminal:

```bash
cd /mnt/c/path/to/retail-data-pipeline-etl
source ~/.venvs/retail-etl/bin/activate
export AIRFLOW_HOME=~/airflow-retail
export AIRFLOW__CORE__DAGS_FOLDER="$PWD/05_airflow/dags"
export AIRFLOW__CORE__LOAD_EXAMPLES=False
airflow db migrate
airflow dags reserialize
airflow dags list-import-errors
```

`AIRFLOW_HOME` stays outside the project, because Airflow writes secret keys there.

## Run

```bash
airflow dags test retail_etl_pipeline 2026-01-02 --conf '{"batch": "day1"}'
airflow dags test retail_etl_pipeline 2026-01-03 --conf '{"batch": "day2"}'
airflow dags test retail_etl_pipeline 2026-01-04 --conf '{"batch": "day2_corrupted"}'
airflow dags test retail_etl_pipeline 2026-01-05 --conf '{"batch": "day3"}'
```

For the web page, run `airflow standalone` and use **Trigger**. With the default SQLite metadata database, some attempts failed in our tests: use a PostgreSQL database, separate from `retail_dw`. Airflow then also needs the driver `asyncpg`:

```bash
pip install asyncpg --constraint https://raw.githubusercontent.com/apache/airflow/constraints-3.0.6/constraints-3.12.txt
export AIRFLOW__DATABASE__SQL_ALCHEMY_CONN="postgresql+psycopg2://<user>:<password>@<windows-host>:5432/airflow_meta"
```

**Without Airflow**, the same six scripts run in the same order:

```powershell
python 05_airflow/scripts/run_without_airflow.py --batch day1
```

It has no retry, no timeout and no run history.

## After a run

```powershell
psql -X -d retail_dw -c "SELECT pipeline_status, publication_status, published_batch_name, open_failures FROM analytics.v_pipeline_freshness"
psql -X -d retail_dw -c "SELECT failure_id, batch_name, task_id, try_number, error_category, sqlstate, resolved_at FROM audit.failed_loads ORDER BY 1"
```

Then click **Refresh** in Power BI: the DAG does not refresh the `.pbix` file.

What was run and what was not: [execution evidence](../07_governance_and_evidence/execution_evidence.md). Live demonstration: [runbook](DEMO_RUNBOOK.md).
