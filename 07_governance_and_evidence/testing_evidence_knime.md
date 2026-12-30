# KNIME evidence

Workflow `retail_data_prep.knwf`, run with KNIME 5.12.1 and NodePit Batch 1.1.0. Run again on 30 December 2026 by the Airflow DAG and by tests K1 to K5: the 24 CSV files of the four batches are identical, line ends aside.

## 1. Outputs of each batch

| Batch | Delivered | `validated` | `pass` | `review` | `rejected` |
|---|---:|---:|---:|---:|---:|
| `day1` | 43,900 | 43,900 | 43,750 | 150 | 0 |
| `day2` | 20 | 20 | 20 | 0 | 0 |
| `day2_corrupted` | 8 | 2 | 0 | 2 | 6 |
| `day3` | 4 | 2 | 2 | 0 | 2 |
| Awkward rows | 10 | 4 | 3 | 1 | 6 |

`validated` = `pass` + `review`. Each run gives the same files, byte for byte (tests K1 to K4 compare the SHA-256). The awkward rows are in [tests/fixtures](../tests/fixtures/fact_sales_kdup.csv): repeated sales, empty keys, an empty quantity (test K5).

## 2. Rejected and reviewed rows

| Batch | Sale | Problem | KNIME | PostgreSQL |
|---|---:|---|---|---|
| `day2_corrupted` | 43921 | Quantity 0 | `INVALID_QUANTITY` | Quarantine |
| | 43922 | Quantity −1 | `INVALID_QUANTITY` | Quarantine |
| | 43923 | Quantity 1.5 | `INVALID_QUANTITY` | Quarantine |
| | 43924 | Discount 0.35 | `INVALID_DISCOUNT` | Quarantine |
| | 43925 | Discount −0.05 | `INVALID_DISCOUNT` | Quarantine |
| | 43926 | Revenue 0 | `INVALID_REVENUE` | Quarantine |
| | 43927, 43928 | Revenue different from the computed one | `REVIEW` | Loaded, `REVIEW` |
| `day3` | 43901 | Number already used in `day2` | `PASS` | Quarantine, `SALE_ID_REUSED` |
| | 43930 | Customer never seen before | `PASS` | Loaded: customers are not checked |
| | 43931 | No product | `MISSING_OR_INVALID_KEY` | Quarantine |
| | 43932 | Quantity 0 | `INVALID_QUANTITY` | Quarantine |

Sale 43901 shows why the second gate exists: KNIME cannot know what is already loaded.

## 3. Defects corrected in the workflow

| Defect | Effect | Correction |
|---|---|---|
| Keys read as integers | `1.0` in `day3` stopped the workflow | Read as text, then converted |
| Joins on `sale_id` | A sale present twice became 8 rows; a sale without `sale_id` disappeared | Joins on the row identifier |
| Floating-point difference | 103 sales wrongly sent to review | Computed amounts rounded to 6 decimals; PostgreSQL decides |
| Fixed paths | The workflow worked on one computer | Placeholder replaced for each run |

## 4. Dimensions, `day1`

| Dataset | Rows | Checks shown by KNIME |
|---|---:|---|
| `dim_date` | 731 | Year, month, day, key and continuity correct. 709 empty `holiday_name`, as expected |
| `dim_product` | 400 | Unique keys and names, complete text, price above cost |
| `dim_store` | 20 | Unique keys and names, three known types, opening dates in the past |

These checks only inform. PostgreSQL enforces them with constraints. The weekday check of `dim_date` was not run.

## 5. Screenshots

[Valid `day2`](screenshots/day2_valid_batch.png) · [corrupted batch](screenshots/day2_corrupted_batch.png) · [rejected rows](screenshots/day2_rejected_records.png) · [rows to review](screenshots/day2_review_records.png) · dimensions: `screenshots/dim_*.png`. They come from the first version of the workflow.
