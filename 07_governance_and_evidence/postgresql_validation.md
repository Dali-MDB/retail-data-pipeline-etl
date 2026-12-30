# PostgreSQL validation

PostgreSQL 17.11, scripts of `04_database/`, separate test server, 30 December 2026. Version 16 or later is needed, because the conversion functions use `pg_input_is_valid`.

## 1. Loads

Database installed with `install.sql`, then four batches loaded by the Airflow DAG. Source: [airflow_database_state.txt](execution_evidence/airflow_database_state.txt) and [validation_queries.txt](execution_evidence/validation_queries.txt).

| After | Dates | Products | Stores | Sales | `PASS` | `REVIEW` | Quarantined | Revenue |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `day1` | 731 | 400 | 20 | 43,900 | 43,750 | 150 | 0 | 2,468,739.88 |
| `day2` | 731 | 400 | 20 | 43,920 | 43,770 | 150 | 0 | 2,470,698.68 |
| `day2_corrupted` | 731 | 400 | 20 | 43,922 | 43,770 | 152 | 6 | 2,470,808.68 |
| `day3` | 731 | 400 | 20 | 43,923 | 43,771 | 152 | 9 | 2,470,845.67 |

Duplicate sales: 0. Orphan sales: 0. Formula mismatches: 0. The monthly, Pareto, product and store views each total 2,470,845.67, like `dw.fact_sales`.

| Audit table | Rows | Content |
|---|---:|---|
| `audit.etl_run_log` | 4 | One row per load |
| `audit.dim_change_audit` | 3 | Prices of products 1, 2 and 3, changed by `day2` |
| `audit.rejected_records` | 9 | Six from `day2_corrupted`, three from `day3` |
| `audit.dq_checks_log` | 36 | Nine rules for each batch, all `PASS` |
| `audit.failed_loads` | 0 | No failure during these four loads |

`analytics.v_pipeline_freshness`: `HEALTHY`, `REFRESHED`, published batch `day3`.

## 2. Failures and rollback

| Case | Result | Proof |
|---|---|---|
| Error in the middle of a load | Sale, price, staging and audit rows all return to their previous state | [Script 07](../04_database/07_transaction_rollback_demo.sql), T47 |
| Failure during the first load | Warehouse empty, SQLSTATE `23503` recorded outside the cancelled transaction | T29 |
| Failure during an incremental load | State unchanged, SQLSTATE `P0001` recorded | T30 |
| Same batch again | `replay`, 0 rows added | T04, T05 |
| Same batch name, other rows | Refused | T32 |
| Two loads at the same time | One waits, no duplicate | T33, T34 |
| Staging replaced by another run | Refused | T35, T36, T36b |

An unknown product in one row does not stop a batch: the row goes to quarantine with `ORPHAN_PRODUCT_KEY` (T26).

## 3. Rights

| Role | Verified | Proof |
|---|---|---|
| `etl_service` | Loads through the procedures. Five direct writes refused | T39 |
| Analyst | Sees the 20 stores | [Script 09](../04_database/09_access_control_demo.sql), T40 |
| Store manager | Sees only the assigned stores, no audit table | Script 09, T40 |
| Auditor | Reads the audit tables | T40 |

## 4. Query plan

Sales by category for 15 January 2025, from [demo_08](execution_evidence/demo_08_query_optimization.txt). Both queries return the same rows.

| Condition | Access to `dw.fact_sales` | Buffers, whole query |
|---|---|---:|
| `date_key + 0 = 20250115` | Sequential scan | 635 |
| `date_key = 20250115` | Index scan | 10 |

Details of the tests: [tests/results.md](../tests/results.md).
