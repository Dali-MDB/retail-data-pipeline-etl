# Architecture and choices

![Architecture](architecture_diagram.png)

## 1. From Workshop #01 to Workshop #02

| | Workshop #01 | Workshop #02 |
|---|---|---|
| Data | One static set of CSV files | Batches: one full load, then new and changed rows |
| Preparation | SQL scripts run by hand | KNIME workflow, repeated for each batch |
| Quality | Not visible | `PASS`, `REVIEW`, `REJECT`; quarantine with a reason |
| Execution | Manual | Airflow: order, retries, timeouts, history |
| Traceability | None | Audit tables, change history, failure log |
| Dashboard | Static files | PostgreSQL views, governance page |

The dataset is the same retail star: 731 dates, 400 products, 20 stores, 43,900 sales.

## 2. Who does what

| Component | Responsibility | Not its responsibility |
|---|---|---|
| **KNIME** | Profiling, cleaning, type conversion, rules on the values of one row, provisional status | Comparing with data already loaded |
| **Airflow** | Order of the steps, parameters, retries, timeouts, history | Transforming data; database consistency |
| **PostgreSQL** | Final validation, exact amounts, transactions, history, privileges, calculations for the dashboard | Reading raw files |
| **Power BI** | Display and exploration | Business rules: they are in SQL |

KNIME and SQL overlap on purpose for the row rules. KNIME shows them to the analyst and rejects early. PostgreSQL applies them again because it is the last gate, it computes in exact decimals, and it alone knows the existing keys. In `day2`, 8 of the 20 valid sales use a product that is not in the batch file: a key check in KNIME would reject them.

## 3. States of the data

| State | Place | Guarantee |
|---|---|---|
| Raw | `02_data/raw/<batch>` | Never modified |
| Processed | `02_data/processed/<batch>`, `02_data/quarantine/<batch>` | Expected files and headers, fingerprint of each file |
| Staged | `staging` | Text columns, so that a bad value can be kept and explained. One batch at a time, with its owner |
| Validated | `dw` | Types, keys, foreign keys, exact `CHECK` constraints |
| Analysis-ready | `analytics` | Four materialized views refreshed together |
| Governance | `audit` | Runs, checks, quarantine, changes, failures, refreshes |

This is the bronze, silver and gold idea, with an audit schema beside it.

## 4. Why PostgreSQL

The workload is about 44,000 sales, three dimensions, small batches, one machine and a student team.

| Need | PostgreSQL | Lakehouse (Delta, Iceberg) | Federation of sources |
|---|---|---|---|
| Atomic load of several tables | Native transaction | Usually one table at a time | Hard |
| Keys and foreign keys enforced | Yes | Generally not | No |
| Rejected rows of any shape | `jsonb` | Yes | Limited |
| Row-level security | Yes | Depends on the engine | Depends on the source |
| Work to install | One server | Engine, storage, catalogue | Low, but slow queries |

A lakehouse becomes interesting with much larger volumes or many formats. Here it would add tools without a benefit.

## 5. Other choices

| Need | Chosen | Alternative | Reason |
|---|---|---|---|
| Preparation | KNIME | Python (pandas) | Each rule is visible, useful for profiling. Python is easier to test and to compare between versions |
| Transformation in the database | SQL and PL/pgSQL | dbt | Good for a larger model. Here, one more tool for seven views |
| Orchestration | Airflow | Windows Task Scheduler, cron | No dependencies, no retry of one step, no history |
| Loading | Delta files | Full reload | Keeps the history and touches only what changed |
| Loading | Delta files | Change data capture | The sources are files: there is no log to read |
| Products | SCD type 1 with an audit of old values | SCD type 2 | The files give no validity dates. Consequence: the profit of past sales uses the current cost |
| Dashboard | Import mode | DirectQuery | Fast pages and small data. Consequence: Power BI has its own refresh |

## 6. Transactions and failures

The run is **not** one big transaction. Each step has its own, and the load of the warehouse is all or nothing. A run token links the files, the staging rows, the quality results and the load, so a step never works on the rows of another run.

After a failure, start the batch again. Details: [transactions, concurrency and recovery](../04_database/CONCURRENCY_AND_RECOVERY.md).

## 7. Limits

- One staging area: batches run one after the other.
- Runs are started by hand.
- No customer file, no basket number, no date of issue in the files.
- Logical backups only. For a production system, WAL archiving would reduce the possible loss.
- Prototype on one machine: no high availability.
