# PostgreSQL validation evidence

Verified using PostgreSQL 17.11, the setup scripts in `04_database/`, and the command-line loader. The [database runbook](../04_database/README.md) lists the input files and commands.

## Load and quality results

| Checkpoint | Dates | Products | Stores | Sales | PASS | REVIEW | Quarantined |
|---|---:|---:|---:|---:|---:|---:|---:|
| Day 1 initial load | 731 | 400 | 20 | 43,900 | 43,647 | 253 | 0 |
| Day 2 valid fixture | 731 | 400 | 20 | 43,920 | 43,667 | 253 | 0 |
| Day 2 corrupted KNIME export | 731 | 400 | 20 | 43,922 | 43,667 | 255 | 6 |

The post-load checks found zero duplicate sale IDs, orphan sales, and revenue formula mismatches. All 43,922 warehouse sales had `business_check = 'OK'`. The six quarantined IDs (43921–43926) were absent from the warehouse. The quarantine held three `INVALID_QUANTITY`, two `INVALID_DISCOUNT`, and one `INVALID_REVENUE` row.

| Product key | Day 1 list price | Day 2 list price |
|---:|---:|---:|
| 1 | 10.99 | 11.49 |
| 2 | 34.99 | 36.99 |
| 3 | 80.99 | 84.99 |

The first Day 2 run recorded three product change records. The retry applied zero sales and zero product changes, including when the sales records were reordered. Retrying Day 2 after a later price update preserved the later price. Reusing the batch name with different staged rows failed. Two concurrent submissions of the corrupted batch produced two warehouse inserts and six quarantine inserts between them.

## Failure and rollback results

- The runnable [rollback demo](../04_database/07_transaction_rollback_demo.sql) inserted a test sale, changed a product price, and wrote the related audit rows inside a transaction. The forced product foreign-key failure restored the prior warehouse, staging, and audit state.
- An incremental batch with a missing referenced product failed after attempting a price update. Both changes were rolled back.
- An incomplete initial snapshot failed its count assertions. The four warehouse tables, fact staging, and batch log were empty afterward.
- Separate loader checks rejected a duplicate sale ID within one batch, a changed payload for an existing sale ID, a missing product key, invalid quantity, unsupported quality status, and an unexpected CSV header. The before and after state matched for each failure.

The valid Day 2 database test used a fixture derived from the supplied 20 raw sales using the documented KNIME rules. The Day 1 and corrupted Day 2 sales came from the supplied KNIME exports. The raw Day 3 batch is included for reference. Its customer-key scenario is outside the foreign-key contract because the project supplies no customer dimension.

## Query optimization

The [query-plan script](../04_database/08_query_optimization.sql) refreshed planner statistics and measured a sales-by-category query for January 15, 2025, on the 43,922-row fact table. Both predicates returned the same four category totals covering 43 sales.

| Predicate | Fact-table access | Fact-table shared buffers hit | Execution time |
|---|---|---:|---:|
| `date_key + 0 = 20250115` | Sequential scan with 43,879 rows filtered out | 667 | 3.490 ms |
| `date_key = 20250115` | Index scan on `fact_sales_date_idx` | 4 | 0.368 ms |

These measurements came from one local run on PostgreSQL 17.11. The access path and buffer counts show the effect of writing the predicate against the indexed column. Execution times vary with data, hardware, and cache state.

## Roles and audit trail

- A login with only `etl_service` loaded Day 1 and both Day 2 batches. Direct product updates and quarantine reads were denied.
- A store manager assigned stores 1 and 2 saw 3,531 sales and two stores. An unassigned manager saw zero. The analyst saw all 43,922 sales and 20 stores. The auditor could read the six quarantine records and could not alter the audit tables or read warehouse sales.
- The product update trigger recorded the three batch price updates with their batch and authenticated login. A direct price change from 11.49 to 12.49 produced one additional audit row with old and new values and the authenticated actor. An update that assigned the same price added no audit row.
- An ETL foreign-key failure rolled back the attempted batch. The failure was recorded separately with SQLSTATE `23503` and the ETL login. The warehouse count remained 43,922 and the successful run count stayed unchanged.
- Upgrading a previously loaded database preserved all 43,922 sales, five existing run logs and three product change records. The previous audit entries retained null actor fields.

Run [the access-control demo](../04_database/09_access_control_demo.sql) to verify store-manager row filtering and analyst access in a workshop database.
