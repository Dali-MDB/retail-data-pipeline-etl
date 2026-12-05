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
