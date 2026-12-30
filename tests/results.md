# Test results

Written by `tests/run_tests.py` on 2026-12-30, PostgreSQL 17.11, Python 3.11.5, Windows. 70 PASSED, 0 FAILED, 0 NOT EXECUTED.

| ID | Scenario | Input | Expected | Actual | Status |
|---|---|---|---|---|---|
| T01 | Empty database | install.sql on a new database | Every object exists, status UNINITIALIZED | 0 months, 0 sales | PASSED |
| T02 | Day 1 full load | KNIME output of day1 | Same rows and revenue as the raw CSV file | (43900, Decimal('2468739.88'), 69238, 150) | PASSED |
| T03 | Day 2 incremental load | 20 sales, 3 prices | 20 inserted, 3 prices updated and audited | ('incremental', 20, 20, 3) | PASSED |
| T04 | Replay of Day 1 after Day 2 | day1 again | Nothing changes, the Day 2 prices stay | ('replay', 43900) | PASSED |
| T05 | Replay of Day 2 in another row order | day2 rows reversed | Recognised as the same batch | replay | PASSED |
| T06 | Corrupted Day 2 | 8 sales, 6 faulty | 2 REVIEW accepted, 6 in quarantine | (8, 2, 2, 6, 6) | PASSED |
| T07 | Day 3 | 4 sales, 3 faulty | 1 accepted, 3 in quarantine; customer 2001 cannot be checked | (4, 1, 3) | PASSED |
| T08 | New sale | one unknown sale_id | Inserted | 1 | PASSED |
| T09 | Corrected sale | same sale_id and keys, new quantity | Updated, old and new values audited | ('UPDATE', '1', '2', 'b') | PASSED |
| T10 | Price update | one product | Only this product changes and the change is audited | (1, '12.99') | PASSED |
| T11 | Three identical copies | the same line three times | 1 accepted, 2 separate quarantine rows | [(2, 'DUPLICATE_SALE_ID'), (3, 'DUPLICATE_SALE_ID')] | PASSED |
| T12 | Conflicting duplicates | one sale_id, two quantities | First line of the file kept | 2 | PASSED |
| T13 | Same key written differently | 80009, 080009 and 80009.0 | One sale, two duplicates | (1, 2) | PASSED |
| T14 | Missing or unreadable keys | empty, blank, NULL, text, 1.5 | 5 rows rejected, the valid one is loaded | (1, 5) | PASSED |
| T15 | Missing or unreadable amounts | NULL, blank, text, NaN, Infinity | All rejected, original values kept | (1, 5) | PASSED |
| T16 | Empty input file | header without rows | Refused by the quality gate, warehouse unchanged | refused: non_empty_staging_sales | PASSED |
| T17 | Missing KNIME output | rejected_records.csv deleted | Explicit error, staging unchanged | refused: KNIME output missing | PASSED |
| T18 | Unexpected header | column renamed in the raw file or in an output | Refused before the database | refused: unexpected CSV header | PASSED |
| T18b | Output changed after KNIME | one digit edited by hand | Refused: the file no longer matches the manifest | refused: changed since KNIME wrote it | PASSED |
| T18e | Line ends changed by Git or a ZIP tool | every CSV file of day2 with LF, then with CRLF | Same manifest accepted, batch loaded once | [('incremental', 20), ('replay', 0)] | PASSED |
| T18c | Outputs of another run | manifest without the current run id | Refused under Airflow | refused: were produced by run | PASSED |
| T18d | Workflow whose nodes changed | path node 200 removed | Refused before KNIME starts | 12 paths patched; refused: 9999 | PASSED |
| T19 | Invalid quantities | 0, -1, 1.5, 3000000000 | 4 INVALID_QUANTITY | ['INVALID_QUANTITY', 'INVALID_QUANTITY', 'INVALID_QUANTITY', 'INVALID_QUANTITY'] | PASSED |
| T20 | Invalid discounts and amounts | 0.31, -0.1, revenue 0, price -5 | Each with its reason | ['INVALID_DISCOUNT', 'INVALID_DISCOUNT', 'INVALID_REVENUE', 'INVALID_UNIT_PRICE'] | PASSED |
| T21 | Invalid times | 25:88:00, now, empty | 3 INVALID_TIME, the valid row is loaded | ['INVALID_TIME', 'INVALID_TIME', 'INVALID_TIME'] | PASSED |
| T22 | Numeric overflow | 1e9999999, 1e50, 40 digits | Row rejected without a database error | 4 rejected | PASSED |
| T23 | Revenue tolerance | differences 0, 0.0199, 0.0200, 0.0201, 0.03 | REVIEW only above 0.02 | ['PASS', 'PASS', 'PASS', 'REVIEW', 'REVIEW'] | PASSED |
| T23b | Floating-point case | sale 1426 of day1: 6 x 47.44, reported 284.66 | Difference exactly 0.02, PASS | (Decimal('0.02'), 'PASS') | PASSED |
| T24 | Inconsistent derived fields | revenue 999.99, claimed difference 0 and PASS | Recomputed as REVIEW; a direct write is refused | (Decimal('988.500'), 'REVIEW'), fact_revenue_difference_exact | PASSED |
| T25 | Wrong category | new sale and correction with category Home | Both CATEGORY_MISMATCH | {'70001': 'CATEGORY_MISMATCH', '70002': 'CATEGORY_MISMATCH'} | PASSED |
| T26 | Unknown product_key | product_key = 9999 | ORPHAN_PRODUCT_KEY, the valid row is loaded | {'1000001': 'ORPHAN_PRODUCT_KEY'} | PASSED |
| T27 | Unknown store_key | store_key = 99 | ORPHAN_STORE_KEY, the valid row is loaded | {'1000001': 'ORPHAN_STORE_KEY'} | PASSED |
| T28 | Unknown date_key | date_key = 20991231 | ORPHAN_DATE_KEY, the valid row is loaded | {'1000001': 'ORPHAN_DATE_KEY'} | PASSED |
| T29 | Failure during the first load | Day 1 with an unknown store dimension file | Everything rolled back, failure logged | ('load_batch', 'DATABASE', '23503', True) | PASSED |
| T30 | Failure during an incremental load | error raised after the inserts | Warehouse, audit and quarantine unchanged, failure logged | ('t', 'load_dw', 'P0001'), state unchanged | PASSED |
| T31 | Retry after a failure | the same batch once the cause is removed | Loaded once, failure cleared | ('HEALTHY', 'REFRESHED') | PASSED |
| T32 | Batch name reused | same name, other contents | Refused (RP002) | refused: already used with different staged rows | PASSED |
| T32b | Batch renamed | same contents, other name | Refused (RP002) | refused: same contents as batch t | PASSED |
| T32c | Old price delivered late | price A, then B, then a new batch with A | Refused (RP003), accepted with --allow-revert | refused: older version of product 1 | PASSED |
| T32d | Old version of a corrected sale | sale A, corrected to B, then A again | STALE_SALE_VERSION, B is kept | {'70001': 'STALE_SALE_VERSION'} | PASSED |
| T32e | sale_id reused | existing sale_id, other store | SALE_ID_REUSED, the original is kept | {'70001': 'SALE_ID_REUSED'} | PASSED |
| T33 | Two simultaneous loads of one batch | same validated staging rows | One load, one replay, one copy of the sale | ['incremental', 'replay'] | PASSED |
| T34 | Two simultaneous loads of different batches | strict CLI, day2 and day2_corrupted | Both loaded, one after the other | (43922, Decimal('2470808.68')) | PASSED |
| T35 | Staging replaced before the quality gate | another run stages its rows | Gate refuses (RP001) | refused: Staging holds batch other, not t | PASSED |
| T36 | Staging replaced after the quality gate | another run, another batch | Load refuses, nothing loaded | refused: Staging holds batch other, not t | PASSED |
| T36b | Staging replaced under the same batch name | another run of the same batch | Load refuses: other run, not validated | refused: has not passed the quality gate | PASSED |
| T36c | Dashboard read during a load | reader while a load is open | Not blocked, sees the last committed state | (43900, 43900) | PASSED |
| T36d | Transaction conflict | SQLSTATE 40001 on the first attempt | The whole transaction runs again | ('done', 2) | PASSED |
| T37 | Triggers | no-op update, delete, truncate | No-op ignored, delete audited, truncate refused | refused: TRUNCATE on dw.fact_sales is not allowed | PASSED |
| T38 | Trigger and rollback | audited update, then ROLLBACK | The audit row disappears with the update | (1, 0) | PASSED |
| T39 | Rights of the ETL role | full pipeline as a member of etl_service | Pipeline works, direct writes refused | 5 direct writes refused | PASSED |
| T40 | Rights of analysts, managers and auditors | 09_access_control_demo.sql | Manager limited to one store by RLS | row scope and 4 table rights verified | PASSED |
| T41 | Freshness states | load, failed refresh, refresh, old failure | REFRESH_PENDING, FAILED, HEALTHY, ATTENTION_REQUIRED | ['HEALTHY', 'REFRESH_PENDING', 'FAILED', 'HEALTHY', 'FAILED', 'ATTENTION_REQUIRED', 'HEALTHY'] | PASSED |
| T42 | Dashboard totals | raw CSV files of the four batches | Every view equals the total recomputed from the raw files | 43923 sales, revenue 2470845.67, units 69278.0, profit 802802.720 | PASSED |
| T43 | Pareto limits | classes recomputed in Python | Same class for the 400 products, 80% line crossed inside A | {'A': 96, 'B': 135, 'C': 169}, class A = 80.06% of revenue | PASSED |
| T43b | Month and product without sales | delete the sales of March 2024 and of product 5 | Zero orders, NULL ratios, tier 'No data' | (None, None, True) | PASSED |
| T44 | Backup and restore | pg_dump, new database, day3 loaded in the copy | Same tables, routines, rules, rights and totals; incremental load works | (43920, 'HEALTHY') | PASSED |
| T45 | Reconciliation of every batch | audit.batch_reconciliation() | staged = accepted + rejected; accepted = new + corrected + unchanged | day1 43900=43900+0; day2 20=20+0; day2_corrupted 8=2+6; day3 4=1+3 | PASSED |
| T47 | Demonstration 07_transaction_rollback_demo.sql | run twice on Day 1 | Succeeds twice and leaves the warehouse unchanged | unchanged | PASSED |
| T48 | Demonstration 08_query_optimization.sql | run twice on Day 1 | Succeeds twice and leaves the warehouse unchanged | unchanged | PASSED |
| T49 | Demonstration 10_intermediate_results_demo.sql | run twice on Day 1 | Succeeds twice and leaves the warehouse unchanged | unchanged | PASSED |
| T50 | Demonstration 12_plpgsql_demo.sql | run twice on Day 1 | Succeeds twice and leaves the warehouse unchanged | unchanged | PASSED |
| T51 | Demonstration 11_concurrency_demo.py | run twice on Day 1 | Succeeds twice and leaves the warehouse unchanged | unchanged | PASSED |
| T52 | Recursive calendar without data | empty warehouse | 0 days, no endless loop | (0, 0, 0) | PASSED |
| T53 | DAG definition, without Airflow | the DAG file read with stand-in classes | Six tasks in order, one run at a time, retries, timeout, callbacks, run id passed on | [('run_knime', 3, 'TASK_KILLED', 'TimeoutError', True)] | PASSED |
| K1 | Genuine KNIME on day1 | raw files, NodePit Batch | Same files as those delivered in 02_data | same SHA-256: fact_sales_processed.csv=43900, validated_records.csv=43900, fact_sales_pass.csv=43750, fact_sales_review.csv=150, rejected_records.csv=0 | PASSED |
| K2 | Genuine KNIME on day2 | raw files, NodePit Batch | Same files as those delivered in 02_data | same SHA-256: fact_sales_processed.csv=20, validated_records.csv=20, fact_sales_pass.csv=20, fact_sales_review.csv=0, rejected_records.csv=0 | PASSED |
| K3 | Genuine KNIME on day2_corrupted | raw files, NodePit Batch | Same files as those delivered in 02_data | same SHA-256: fact_sales_processed.csv=8, validated_records.csv=2, fact_sales_pass.csv=0, fact_sales_review.csv=2, rejected_records.csv=6 | PASSED |
| K4 | Genuine KNIME on day3 | raw files, NodePit Batch | Same files as those delivered in 02_data | same SHA-256: fact_sales_processed.csv=4, validated_records.csv=2, fact_sales_pass.csv=2, fact_sales_review.csv=0, rejected_records.csv=2 | PASSED |
| K5 | Genuine KNIME on duplicates and missing values | tests/fixtures, 10 lines | 4 accepted (1 REVIEW), 6 rejected after SQL | (10, 4, 1, 6) | PASSED |
