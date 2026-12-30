# Execution evidence

Current version, run on 28 and 30 December 2026 on Windows 11. Everything below was executed, except the lines marked otherwise.

## 1. What was run, and with what

| Component | Version | Status |
|---|---|---|
| PostgreSQL | 17.11, separate test server, new databases | Executed |
| KNIME with NodePit Batch | 5.12.1 and 1.1.0 | Executed on the four batches and on a batch of awkward rows |
| The six scripts of the DAG, in order | Python 3.11.5, `run_without_airflow.py` | Executed with KNIME, on the four batches |
| Airflow, current DAG | 3.0.6, WSL2 | Executed with KNIME on the four batches, then replay and failures: section 2 |
| Airflow, earlier versions of the DAG | 3.0.6 | Executed: section 5 |
| Power BI | Desktop 2.159 | The report was corrected and its six pages viewed. **Its refresh through the PostgreSQL connection was not executed** |

## 2. The DAG in Airflow, with KNIME

Airflow 3.0.6 with its scheduler, in WSL2 (Debian, Python 3.12.16). The DAG started the Windows `knime.exe` and wrote to a PostgreSQL 17.11 test server.

| Batch | Mode | Delivered | Accepted | To review | Rejected | Sales after | Status |
|---|---|---:|---:|---:|---:|---:|---|
| `day1` | initial | 43,900 | 43,900 | 150 | 0 | 43,900 | `HEALTHY` |
| `day2` | incremental | 20 | 20 | 0 | 0 | 43,920 | `HEALTHY` |
| `day2_corrupted` | incremental | 8 | 2 | 2 | 6 | 43,922 | `HEALTHY` |
| `day3` | incremental | 4 | 1 | 0 | 3 | 43,923 | `HEALTHY` |

The 24 tasks succeeded at the first attempt. `day1` and `day2` were asked at the same time: `day2` waited. `day2` also changed three prices: product 1 from 10.99 to 11.49, product 2 from 34.99 to 36.99, product 3 from 80.99 to 84.99.

### Replay and failures

Run on a copy of the database, so the state above stays clean.

| Run | What was done | Result |
|---|---|---|
| `fail_replay_day2` | `day2` again | `replay`, 0 rows added |
| `fail_missing_day9` | A batch that does not exist | Three attempts, each one in `audit.failed_loads`; the last is `final_failure`. Five tasks not run. Status `FAILED`, still 43,923 sales |
| Next successful batch | `day3` again | Status `ATTENTION_REQUIRED`: the failure of `day9` stays open. `HEALTHY` after `audit.resolve_failure` |
| `fail_killed_task`, `fail_killed_again_2`, `fail_killed_again_3` | `run_knime` killed during its first attempt | The retry succeeded each time, 0 rows added. **`TASK_KILLED` was recorded in two cases out of three** |
| Batch name `day1; touch /tmp/pwned` | Refused by the pattern of the parameter | No run created |

**Known limit.** In `fail_killed_task`, Airflow stopped its own task process before it called `on_retry_callback`: the attempt is in the Airflow log, not in `audit.failed_loads`. The cause was not found. Five small test DAGs with the same callbacks (error, kill, timeout) recorded their ten attempts out of ten.

`fail_killed_again_3` was also cut by a stop of Airflow during its second attempt. After the restart, Airflow ran the task again and the run succeeded.

`fail_killed_day3` is an ordinary replay: the command that should have killed its task did not exist on that machine.

Proof: [all the tasks](execution_evidence/airflow_runs.txt), [task logs](execution_evidence/airflow_task_logs.txt), [state of the databases](execution_evidence/airflow_database_state.txt), screenshots `airflow_1` to `airflow_4`.

### Installation used for this test

Airflow was installed without Internet, from downloaded packages that do not all match version 3.0.6. Four adaptations were needed **in that installation, not in the project**:

- `strict_content_type` of FastAPI set to `False`;
- the asynchronous connection of Airflow pointed to an unused file, because `asyncpg` was missing;
- an explicit token issuer (`AIRFLOW__API_AUTH__JWT_ISSUER`), after a restart;
- one template call of the web interface, to open its pages.

Install Airflow with its constraints file, as in the [README of 05_airflow](../05_airflow/README.md), to get matching versions. That installation was not tested here.

### Same scripts without Airflow

The six scripts were also run in order with KNIME by `run_without_airflow.py`, with the same result, on 28 December: [log](execution_evidence/end_to_end_run_with_knime.txt), [state of the database](execution_evidence/database_state.txt).

## 3. Figures

[kpi_reconciliation.txt](execution_evidence/kpi_reconciliation.txt) computes each main figure three times: from the raw files in Python, from `dw`, and from `analytics`. All agree.

| Figure | After `day2` | After the four batches |
|---|---:|---:|
| Sales | 43,920 | 43,923 |
| Revenue | 2,470,698.68 | 2,470,845.67 |
| Gross profit | 802,753.49 | 802,802.72 |
| Units | 69,274 | 69,278 |
| Sales to review | 150 | 152 |

## 4. Tests and demonstrations

**Automated tests: 70 passed, 0 failed** on 30 December 2026, KNIME included. Details: [tests/results.md](../tests/results.md).

| Script | Shows | Output |
|---|---|---|
| `07` | An error in the middle of a load changes nothing. The `ERROR` in the output is intended | [output](execution_evidence/demo_07_transaction_rollback_demo.txt) |
| `08` | Same result, 635 buffers without the index and 10 with it | [output](execution_evidence/demo_08_query_optimization.txt) |
| `09` | Rights of each role | [output](execution_evidence/demo_09_access_control_demo.txt) |
| `10` | Every kind of intermediate result | [output](execution_evidence/demo_10_intermediate_results_demo.txt) |
| `11` | 22 behaviours of two sessions | [output](execution_evidence/demo_11_concurrency_demo.txt) |
| `12` | PL/pgSQL features | [output](execution_evidence/demo_12_plpgsql_demo.txt) |
| `validation_queries.sql` | Counts, duplicates, orphans, totals | [output](execution_evidence/validation_queries.txt) |
| `backup_restore.py` | Restored copy identical to the original | [output](execution_evidence/backup_and_restore.txt) |

Times depend on the machine and on what is already in memory. The number of buffers is the stable measure.

## 5. Airflow runs of earlier versions

These logs show how the DAG behaves in Airflow. They do **not** prove the current version. Files: [earlier_version](execution_evidence/earlier_version/).

| Date | DAG | KNIME | Runs |
|---|---|---|---|
| 14 December 2026 | First version, five tasks, WSL2 | Genuine | [`day1`, `day2`: success](execution_evidence/earlier_version/airflow_original_runs_with_knime.txt) |
| 28 December 2026 | Second version, six tasks, Linux container | **Replaced by a Python stand-in** that wrote its files | [All tasks](execution_evidence/earlier_version/airflow_task_runs.txt): [incremental](execution_evidence/earlier_version/airflow_day2_incremental.txt), [corrupted batch](execution_evidence/earlier_version/airflow_day2_corrupted.txt), [replay](execution_evidence/earlier_version/airflow_day2_replay.txt), [failure after three attempts](execution_evidence/earlier_version/airflow_day9_failure.txt) |

The numbers of `REVIEW` sales in these logs come from the old floating-point rule.

## 6. Screenshots

| Screenshots | Origin |
|---|---|
| `airflow_1` to `airflow_4` | Airflow, runs of section 2 |
| `dashboard_1` to `dashboard_6` | Current report, 28 December: same four batches, same figures |
| `day2_*`, `dim_*` | KNIME, first version of the workflow. Their results are the same today |
| `earlier_version/day1_sales_quality_status.png` | KNIME, before the correction of the revenue rule: 253 `REVIEW` instead of 150 |
