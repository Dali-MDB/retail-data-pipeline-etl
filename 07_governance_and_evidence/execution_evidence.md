# Execution evidence

Current version, run on 28 December 2026 on Windows 11. Everything below was executed, except the lines marked otherwise.

## 1. What was run, and with what

| Component | Version | Status |
|---|---|---|
| PostgreSQL | 17.11, separate test server, new databases | Executed |
| KNIME with NodePit Batch | 5.12.1 and 1.1.0 | Executed on the four batches and on a batch of awkward rows |
| The six scripts of the DAG, in order | Python 3.11.5, `run_without_airflow.py` | Executed with KNIME, on the four batches |
| Airflow, current DAG | 3.0.6 | **Not executed.** No Linux with Airflow was available. Only its definition is tested (T53) |
| Airflow, earlier versions of the DAG | 3.0.6 | Executed: section 5 |
| Power BI | Desktop 2.159 | The report was corrected and its six pages viewed. **Its refresh through the PostgreSQL connection was not executed** |

## 2. Complete run with KNIME

Log: [end_to_end_run_with_knime.txt](execution_evidence/end_to_end_run_with_knime.txt). State of the database afterwards: [database_state.txt](execution_evidence/database_state.txt).

| Batch | Mode | Delivered | Accepted | To review | Rejected | Sales after | Status |
|---|---|---:|---:|---:|---:|---:|---|
| `day1` | initial | 43,900 | 43,900 | 150 | 0 | 43,900 | `HEALTHY` |
| `day2` | incremental | 20 | 20 | 0 | 0 | 43,920 | `HEALTHY` |
| `day2_corrupted` | incremental | 8 | 2 | 2 | 6 | 43,922 | `HEALTHY` |
| `day3` | incremental | 4 | 1 | 0 | 3 | 43,923 | `HEALTHY` |

`day2` also changed three prices: product 1 from 10.99 to 11.49, product 2 from 34.99 to 36.99, product 3 from 80.99 to 84.99.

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

**Automated tests: 69 passed, 0 failed**, KNIME included. Details: [tests/results.md](../tests/results.md).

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
| `dashboard_1` to `dashboard_6` | Current report, data of section 2 |
| `day2_*`, `dim_*` | KNIME, first version of the workflow. Their results are the same today |
| `earlier_version/day1_sales_quality_status.png` | KNIME, before the correction of the revenue rule: 253 `REVIEW` instead of 150 |
