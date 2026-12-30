# PostgreSQL warehouse

Database `retail_dw`, PostgreSQL 16 or later. Installation: see the [project README](../README.md#install).

## Scripts

| File | Role |
|---|---|
| `install.sql` | Runs `00` to `06` and `comments.sql` on an empty database. Refuses an existing warehouse |
| `00_create_roles.sql` | The four group roles. They belong to the server, not to the database |
| `00_init_schemas.sql`, `01`, `02`, `03` | Schemas, staging tables, warehouse tables, audit tables and triggers |
| `04_functions_and_procedures.sql` | Conversion functions, quality rules, load procedure, reconciliation |
| `05_analytics_views.sql` | Four materialized views, three governance views, refresh procedure |
| `06_rbac_and_rls.sql` | Privileges and row-level security |
| `comments.sql` | Description of each table, column and routine. Source of the data dictionary |
| `load_batch.py` | Strict loader: staging and load in one transaction |
| `backup_restore.py` | Backup, and restore into a new database with a full comparison |
| `validation_queries.sql` | Counts, totals, duplicates, orphans, reconciliation |
| `07` to `12` | Demonstrations, listed below |

## Routines

| Routine | Kind | Called by | Role |
|---|---|---|---|
| `staging.safe_bigint`, `safe_integer`, `safe_numeric`, `safe_time` | Scalar functions | Rules and load | Convert a text, or return `NULL`. One bad value rejects its row and not the batch |
| `staging.claim_batch` | Function returning a row | Quality gate, load | Locks staging and checks that it still holds the batch of this run |
| `staging.profile_table` | Table function, dynamic SQL with `%I` | Quality gate | Missing and distinct values of each column |
| `staging.apply_sql_rules` | Table function | Quality gate | Gives each faulty row its first rejection reason |
| `dw.calculate_revenue`, `dw.revenue_check` | Scalar functions | Load, `CHECK` constraints | Exact revenue and its status |
| `dw.load_staged_batch` | Procedure | `load_dw.py`, `load_batch.py` | Loads one batch |
| `audit.batch_reconciliation` | Table function | `audit_summary.py` | Compares delivered, accepted, rejected and stored rows |
| `audit.record_failed_load`, `resolve_failure` | Functions | Task scripts, operator | Open and close a failure |
| `audit.log_product_update`, `log_sale_change`, `forbid_truncate` | Trigger functions | Triggers | Keep old values, refuse a `TRUNCATE` that would escape them |
| `analytics.refresh_dashboard` | Procedure | `refresh_dashboard.py` | Refreshes the four views in one transaction |

## What a batch is

This is the contract between the files and the warehouse.

| Point | Rule |
|---|---|
| Identification | The folder name, for example `day2`. It is unique |
| Content | New and changed rows only (delta). `day1` holds everything. A batch contains at least one sale |
| Immutability | A delivered batch never changes. The same name with other rows is refused (`RP002`). A correction comes in a new batch |
| Same content, new name | Refused (`RP002`) |
| Order | Batches are loaded in delivery order. The files hold no date of issue, so the order itself cannot be checked |
| Late file | Refused when a row equals a version already replaced (`RP003` for a product; the sale goes to quarantine as `STALE_SALE_VERSION`). An old version that the warehouse never held cannot be recognised |
| Replay | Same name and same rows, in any order: 0 changes, logged as `replay` |
| Precedence | The last loaded version wins. `--allow-revert` accepts a wanted return to old values |

There is no change data capture and no watermark: the sources are files.

### New sale, correction or duplicate

| Case | Test | Result |
|---|---|---|
| New sale | The `sale_id` is not in the warehouse | Inserted |
| Identical sale | Same `sale_id`, same values | Unchanged |
| Corrected sale | Same `sale_id`, customer, store, product and date; another quantity, price, discount, revenue or time | Updated. The old values go to `audit.fact_change_audit` |
| Reused number | Same `sale_id`, but another customer, store, product or date | Quarantine, `SALE_ID_REUSED` |
| Duplicate in the batch | `sale_id` present several times in the same batch. `80009` and `080009` are the same number | The first line of the raw file is kept, each other line goes to quarantine as `DUPLICATE_SALE_ID` |

If the first line of a duplicate is itself faulty, no line of this number is loaded: nothing says which copy is right.

### Reconciliation

- `staged_rows = accepted_rows + rejected_rows`
- `accepted_rows = sales_inserted + sales_updated + sales_unchanged`

Two `CHECK` constraints on `audit.etl_run_log` enforce both. For a replay, the first three figures repeat those of the first load, and everything accepted is counted as unchanged.

A rejected line is identified by its batch and its line in the raw file. Three identical copies of a sale give 1 accepted row and 2 quarantine rows, and a replay adds none.

## Exact amounts

`calculated_revenue = quantity * unit_price * (1 - discount_pct)`, in `numeric`, without rounding. A sale is `REVIEW` when `abs(revenue - calculated_revenue) > 0.02`. Exactly 0.02 passes.

The load ignores the amounts and the status computed by KNIME. It computes them from the four original values, and four `CHECK` constraints refuse a row whose stored amounts disagree. The reported revenue is never changed. `etl_run_log.reclassified_rows` counts the sales whose KNIME status was changed.

## Transactions

| Step | Transaction |
|---|---|
| `load_staging` | Replaces the staging tables and writes the owner in `staging.stg_batch` |
| `run_dq_checks` | Applies the rules, writes the results, marks the batch as validated |
| `load_dw` | Dimensions, sales, quarantine and run log: all or nothing |
| `refresh_dashboard` | The four views together, and the refresh log |
| Failure log | Its own transaction, so that it survives the rollback |

Each step first checks that staging still belongs to its run. The strict loader `load_batch.py` puts staging and load in a single transaction and applies no quarantine rule of its own: a faulty `PASS` row stops the batch.

More: [transactions, concurrency and recovery](CONCURRENCY_AND_RECOVERY.md).

## Status shown on the dashboard

| `pipeline_status` | Meaning |
|---|---|
| `UNINITIALIZED` | Nothing was loaded yet |
| `FAILED` | The last thing that happened is a failure, or nothing was ever loaded successfully |
| `ATTENTION_REQUIRED` | A later run succeeded, but an older failure is still open |
| `REFRESH_PENDING` | The warehouse is ahead of the published views |
| `HEALTHY` | No open failure, and the views show the current warehouse |

`publication_status` is `UNINITIALIZED`, `REFRESH_PENDING` or `REFRESHED`, and concerns the PostgreSQL views only. A failure closes when its own batch succeeds later, or by hand with `audit.resolve_failure(id, note)`. A replay of another batch does not hide it.

PostgreSQL cannot know when Power BI was refreshed. The column `read_at` holds the time of the query, so once imported it is the time of the Power BI refresh.

## Roles

| Group role | Can read | Can write |
|---|---|---|
| `etl_service` | Staging, warehouse, part of the run log | Staging. The warehouse only through `dw.load_staged_batch` and `analytics.refresh_dashboard` |
| `bi_analyst` | Warehouse (all stores) and `analytics`, including the quarantine detail. Not the `audit` tables | Nothing |
| `store_manager` | Dates, products, and the stores and sales assigned to the login | Nothing |
| `auditor` | `audit` logs and `analytics` governance views | Nothing |

The procedures that write use `SECURITY DEFINER` with a fixed `search_path`. The others use the rights of the caller. To assign a store to a login:

```sql
GRANT store_manager TO manager_login;
INSERT INTO audit.store_manager_store (manager_role, store_key) VALUES ('manager_login', 1);
```

Do not give `bi_analyst` to the same login: PostgreSQL adds up the policies.

## Demonstrations

Each script cleans up after itself and leaves the data unchanged. Run them as the database owner, `09` as a superuser.

| Script | Shows |
|---|---|
| `07_transaction_rollback_demo.sql` | An error in the middle of a load undoes sales, prices, staging and audit |
| `08_query_optimization.sql` | Index and sequential scan, buffers, medians of seven runs, same result |
| `09_access_control_demo.sql` | What each role can and cannot do |
| `10_intermediate_results_demo.sql` | Subqueries, CTE, recursive CTE, temporary table, view, materialized view |
| `11_concurrency_demo.py` | The five anomalies of the course, write skew, deadlock, locks, savepoint |
| `12_plpgsql_demo.sql` | `OUT`, `INOUT`, `BEFORE`, statement and `INSTEAD OF` triggers, loops, diagnostics |

Outputs and measured times: [execution evidence](../07_governance_and_evidence/execution_evidence.md).
