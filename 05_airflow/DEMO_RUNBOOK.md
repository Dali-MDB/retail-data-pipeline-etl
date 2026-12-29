# Demonstration runbook

Ten minutes. The slow part, `day1`, is loaded the day before. Commands are for PowerShell, from the project folder.

## The day before

**1. A clean database.** Nothing is deleted. If `retail_dw` exists, rename it first (close Power BI and other connections):

```powershell
$env:PGHOST = "localhost"; $env:PGPORT = "5432"; $env:PGUSER = "postgres"
psql -X -d postgres -c "ALTER DATABASE retail_dw RENAME TO retail_dw_before_demo"
createdb retail_dw
psql -X -v ON_ERROR_STOP=1 -d retail_dw -f 04_database/install.sql
```

Create the login `etl_loader` if the server does not have it ([README](../README.md#install)).

**2. The first two batches.** With Airflow, in WSL2, terminal prepared as in the [guide](README.md#install):

```bash
airflow dags test retail_etl_pipeline 2026-01-02 --conf '{"batch": "day1"}'
airflow dags test retail_etl_pipeline 2026-01-03 --conf '{"batch": "day2"}'
```

Or without Airflow:

```powershell
python 05_airflow/scripts/run_without_airflow.py --batch day1
python 05_airflow/scripts/run_without_airflow.py --batch day2
```

**3. Check.**

| Check | Expected |
|---|---|
| Dates, products, stores | 731, 400, 20 |
| Sales | 43,920, of which 150 to review |
| Revenue | 2,470,698.68 |
| Prices of products 1, 2, 3 | 11.49, 36.99, 84.99 |
| `audit.etl_run_log` | 2 rows: `initial`, `incremental` |
| `audit.dq_checks_log` | 18 rows, all `PASS` |
| `analytics.v_pipeline_freshness` | `HEALTHY`, `REFRESHED`, `day2` |

**4. Power BI.** Open the report, click **Refresh**, save.

## Live

| Min | Show | Command |
|---|---|---|
| 0–1 | Architecture diagram: who does what | `01_architecture/architecture_diagram.png` |
| 1–2 | KNIME workflow: rules, three outputs | KNIME, or the screenshots |
| 2–4 | Faulty batch: 8 rows, 2 loaded, 6 in quarantine | Command 1 |
| 4–5 | Same batch again: `replay`, 0 rows added | Command 1 again |
| 5–6 | An error in the middle of a load leaves nothing | Command 2 |
| 6–7 | Index, buffers, same result | Command 3 |
| 7–8 | Two sessions: lost update, dirty read, deadlock | Command 4 |
| 8–10 | Dashboard: refresh, quarantine page, status | Power BI |

Command 1, with Airflow (`--conf '{"batch": "day2_corrupted"}'`) or without:

```powershell
python 05_airflow/scripts/run_without_airflow.py --batch day2_corrupted
```

Commands 2 to 4, as the database owner. They leave the data unchanged.

```powershell
psql -X -d retail_dw -f 04_database/07_transaction_rollback_demo.sql
psql -X -d retail_dw -f 04_database/08_query_optimization.sql
$env:PGDATABASE = "retail_dw"; python 04_database/11_concurrency_demo.py
```

After `day2_corrupted`: 43,922 sales, 152 to review, 6 in quarantine, revenue 2,470,808.68.

**A failure, if asked** (start it early with Airflow: two retries, one minute apart):

```powershell
python 05_airflow/scripts/run_without_airflow.py --batch day9
psql -X -d retail_dw -c "SELECT failure_id, batch_name, task_id, error_category, resolved_at FROM audit.failed_loads"
```

The status becomes `FAILED`. `day9` does not exist, so no later run can clear it. Close it by hand:

```powershell
psql -X -d retail_dw -c "SELECT audit.resolve_failure(1, 'Wrong batch name')"
```

## If something does not work

| Problem | Do this |
|---|---|
| Airflow does not start | `run_without_airflow.py`: same six scripts. Show the DAG file |
| KNIME does not start | Add `--skip-knime`: it uses the KNIME files already in `02_data` |
| Power BI does not refresh | The file opens with its saved data. Query `analytics.v_pipeline_freshness` in `psql` |
| PostgreSQL does not start | [Execution evidence](../07_governance_and_evidence/execution_evidence.md) and screenshots |
