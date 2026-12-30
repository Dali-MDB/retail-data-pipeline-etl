# Reliable Retail Data Pipeline (Workshop #02)

A batch pipeline that turns daily CSV files into checked, traceable, analysis-ready data.

`Raw CSV → KNIME → PostgreSQL (staging → dw → analytics, with audit) → Power BI`, orchestrated by Apache Airflow.

It extends Workshop #01, a set of SQL analyses and a dashboard built on static files.

![Architecture](01_architecture/architecture_diagram.png)

## Contents

| Folder | Content |
|---|---|
| [01_architecture](01_architecture/architecture_justification.md) | Diagram, responsibilities, choices and alternatives |
| 02_data | Raw batches (never modified), KNIME outputs, quarantine files |
| [03_knime](03_knime/README.md) | Workflow, [rule of each node](03_knime/knime_rules_mapping.md) |
| [04_database](04_database/README.md) | SQL scripts, loader, backup, demos, [transactions, concurrency and recovery](04_database/CONCURRENCY_AND_RECOVERY.md) |
| [05_airflow](05_airflow/README.md) | DAG, task scripts, [demo runbook](05_airflow/DEMO_RUNBOOK.md) |
| [06_dashboard](06_dashboard/dashboard_changes.md) | Power BI report, measures and business definitions |
| 07_governance_and_evidence | [Quality rules](07_governance_and_evidence/data_quality_rules.md), [lineage](07_governance_and_evidence/data_lineage.md), [dictionary](07_governance_and_evidence/data_dictionary_v2.xlsx), [execution evidence](07_governance_and_evidence/execution_evidence.md) |
| [08_report_and_presentation](08_report_and_presentation/Workshop02_Project_Report.pdf) | Report (PDF and LaTeX), slides |
| [tests](tests/README.md) | Automated tests and their [last results](tests/results.md) |

## Who did what

| Member | Part | Start here |
|---|---|---|
| 1 | KNIME preparation and data quality | [03_knime](03_knime/README.md), [quality rules](07_governance_and_evidence/data_quality_rules.md), [KNIME evidence](07_governance_and_evidence/testing_evidence_knime.md) |
| 2 | PostgreSQL warehouse and governance | [04_database](04_database/README.md), [PostgreSQL validation](07_governance_and_evidence/postgresql_validation.md) |
| 3 | Airflow orchestration | [05_airflow](05_airflow/README.md), [demo runbook](05_airflow/DEMO_RUNBOOK.md) |
| 4 | Analytics and dashboard | [Analytics views](04_database/05_analytics_views.sql), [dashboard](06_dashboard/dashboard_changes.md), [handoff](MEMBER4_HANDOFF.md) |

## Requirements

| Software | Version | Needed for |
|---|---|---|
| PostgreSQL, with `psql`, `pg_dump`, `pg_restore` | 16 or later (tested with 17.11) | Everything |
| Python | 3.10 or later (tested with 3.11) and `psycopg2-binary` | Everything |
| KNIME Analytics Platform with NodePit Batch | 5.12.1 and 1.1.0 | Producing the prepared files again. They are already in `02_data` |
| Apache Airflow, in WSL2 or Linux | 3.0.6 with Python 3.12 | Orchestration |
| Power BI Desktop | 2.159 or later | The report |

## Install

PowerShell, from this folder.

```powershell
python -m venv venv
.\venv\Scripts\Activate.ps1
pip install psycopg2-binary
```

**1. Database.** `install.sql` creates the group roles, the four schemas, the tables, the routines, the views and the privileges. It stops without changing anything if the warehouse already exists.

```powershell
$env:PGHOST = "localhost"; $env:PGPORT = "5432"; $env:PGUSER = "postgres"
createdb retail_dw
psql -X -v ON_ERROR_STOP=1 -d retail_dw -f 04_database/install.sql
```

If a `retail_dw` from an earlier version exists, keep it under another name first. Close Power BI and other connections, then:

```powershell
psql -X -d postgres -c "ALTER DATABASE retail_dw RENAME TO retail_dw_old"
```

**2. Login of the pipeline.** It only needs the group role `etl_service`. `\password` asks for the password without showing it.

```powershell
psql -X -d retail_dw -c "CREATE ROLE etl_loader LOGIN IN ROLE etl_service"
psql -X -d retail_dw -c "\password etl_loader"
```

**3. Settings.** Copy `.env.example` to `.env` and fill it in. The `PGHOST`, `PGUSER`... variables of the terminal take priority over `.env`: open a new terminal before running the pipeline as `etl_loader`.

## Run

| Way | Command | Notes |
|---|---|---|
| Airflow | See the [Airflow guide](05_airflow/README.md) | The normal way: retries, timeouts, history |
| Without Airflow | `python 05_airflow/scripts/run_without_airflow.py --batch day1` | Same six steps, same checks |
| Without Airflow or KNIME | `python 05_airflow/scripts/run_without_airflow.py --batch day1 --skip-knime` | Uses the KNIME files already in `02_data` |
| Strict loader | `python 04_database/load_batch.py --help` | One transaction for everything; one bad row stops the batch |

Run the batches in this order. The first one is the full load, the others are incremental.

| Batch | Content | Delivered | Accepted | Rejected | Sales in the warehouse |
|---|---|---:|---:|---:|---:|
| `day1` | Full load; 150 sales to review | 43,900 | 43,900 | 0 | 43,900 |
| `day2` | 20 new sales, 3 price changes | 20 | 20 | 0 | 43,920 |
| `day2_corrupted` | Faulty rows; 2 sales to review | 8 | 2 | 6 | 43,922 |
| `day3` | Reused number, missing key, zero quantity | 4 | 1 | 3 | 43,923 |

**Check:** `psql -X -d retail_dw -f 04_database/validation_queries.sql`

**Dashboard:** the last database step refreshes the PostgreSQL views. Power BI works in Import mode: open `06_dashboard/retail_analytics_v2.pbix` and click **Refresh** to import them.

## Test, back up, restore

```powershell
python tests/run_tests.py
python 04_database/backup_restore.py backup --file ..\backups\retail_dw.dump
python 04_database/backup_restore.py restore --file ..\backups\retail_dw.dump --database retail_dw_copy
```

The tests create their own databases and drop only those. The backup never overwrites a file, and the restore never overwrites a database.

## Troubleshooting

| Message | Cause | Action |
|---|---|---|
| `… changed since KNIME wrote it` | A CSV file was edited after KNIME. Line ends do not count | Run the batch again with KNIME |
| `Staging holds batch …` or `belongs to run …` | Another run replaced the staging rows | Start the batch again from the first step |
| `Batch name already used with different staged rows` | A delivered batch was changed | Send the corrections under a new batch name |
| `has the same contents as batch …` | An old batch was renamed | Nothing to load |
| `would restore an older version` | An old file arrived late | Check the file. For a wanted return to old values, add `--allow-revert` |
| Status `REFRESH_PENDING` | The warehouse is ahead of the views | `python 05_airflow/scripts/refresh_dashboard.py` |
| Status `FAILED` or `ATTENTION_REQUIRED` | A failure is still open | See `audit.failed_loads`, run the batch again, or close it with `SELECT audit.resolve_failure(id, 'note')` |
| Power BI says the queries come from a newer version | The file was saved with a later Desktop | Close the message, or update Power BI Desktop |

## Known limits

- The input is a set of delta files. Nothing detects changes in a source system, and nothing watches the folder: a run is started by hand.
- The files carry no version number. A late file is refused only when its values equal a version already replaced.
- The source has no customer file, so `customer_key` is not checked. It has no basket number either: one row is one product sold.
- Products keep their current cost only (SCD type 1). A cost change also changes the profit of past sales. The old values stay in `audit.dim_change_audit`.
