# Testing Evidence

## 1. Testing objective

The purpose of testing is to verify that the KNIME workflow:
- Processes the initial datasets.
- Produces the expected output files.
- Handles additional valid sales records.
- Separates business-rule violations from records requiring review.
- Can switch input datasets through flow-variable configuration.

The tests below reflect the execution results confirmed during development.

## 2. Day 1: Initial datasets

### Input datasets

| Dataset | Rows |
|---|---:|
| `dim_date` | 731 |
| `dim_product` | 400 |
| `dim_store` | 20 |
| `fact_sales` | 43,900 |

### Dimension checks

- `dim_date`: 731 records. The executed year, month, day, date-key, parsing and continuity checks passed.
- `dim_product`: 400 unique product keys. Product and price validation each returned 400 OK.
- `dim_store`: 20 unique store keys. Store type, opening-date and future-date checks returned 20 OK.

### Sales classification

| Status | Records |
|---|---:|
| PASS | 43,647 |
| REVIEW | 253 |
| REJECT | 0 |
| **Total** | **43,900** |

The 253 REVIEW records were preserved for investigation.

### Generated sales outputs

| Output file | Expected records |
|---|---:|
| `fact_sales_processed.csv` | 43,900 |
| `fact_sales_pass.csv` | 43,647 |
| `fact_sales_review.csv` | 253 |
| `validated_records.csv` | 43,900 |
| `rejected_records.csv` | 0 data rows |

The rejected output contains its CSV header even when there are no rejected data records.

## 3. Day 2: Valid incremental batch

### Input

`fact_sales_day2.csv`

The batch contains 20 additional valid sales records with IDs from 43901 to 43920.

### Confirmed results

| Output | Records |
|---|---:|
| `fact_sales_processed.csv` | 20 |
| `fact_sales_pass.csv` | 20 |
| `fact_sales_review.csv` | 0 |
| `validated_records.csv` | 20 |
| `rejected_records.csv` | 0 |

**Conclusion:** all 20 records were classified as PASS during the test.

The product update file was prepared separately. This test does not establish that those dimension updates were applied.

## 4. Day 2: Corrupted sales batch

### Input

`fact_sales_corrupted.csv`

This batch contains eight intentionally corrupted records.

### Rejected records

Six records were classified as REJECT:

| Sale ID | Detected issue | Result |
|---:|---|---|
| 43921 | Quantity equals zero | INVALID_QUANTITY |
| 43922 | Negative quantity | INVALID_QUANTITY |
| 43923 | Fractional quantity | INVALID_QUANTITY |
| 43924 | Discount exceeds 30% | INVALID_DISCOUNT |
| 43925 | Negative discount | INVALID_DISCOUNT |
| 43926 | Invalid revenue | INVALID_REVENUE |

### Review records

Two records were classified as REVIEW:

| Sale ID | Business check | Revenue check | Final status |
|---:|---|---|---|
| 43927 | OK | REVIEW | REVIEW |
| 43928 | OK | REVIEW | REVIEW |

The negative-discount record also had a revenue discrepancy, but the business-rule rejection took priority in the final classification.

### Confirmed classification

| Status | Records |
|---|---:|
| PASS | 0 |
| REVIEW | 2 |
| REJECT | 6 |
| **Total** | **8** |

**Conclusion:** the workflow correctly separated the six business-rule failures from the two records requiring revenue review.

## 5. Day 3: Failure-test batch

### Prepared input

`fact_sales_day3_failure.csv`

The prepared batch contains scenarios intended to test:
- Duplicate `sale_id` values.
- A `customer_key` value outside the existing customer-key range.
- A missing `product_key`.
- A zero quantity.

The customer-key scenario is not a confirmed foreign-key violation in this component because customer-dimension validation is outside scope.

**Execution status:** the batch was prepared and copied into the project directory. No execution result has been confirmed here. It must not be reported as a successful test until it has been run and its outputs inspected.

## 6. Flow-variable parameterization test

The four main input readers were configured using:

`String Configuration → String to Path → Variable Output → CSV Reader`

The CSV Reader flow-variable parameter is:

`csvReaderParameters → multiFileSelectionParams → source → path`

The path variable must be of type `FSLocationVariableType`.

The five sales writers and three dimension writers were also parameterized using the same String Configuration and String to Path approach.

The input configuration was tested by switching between the initial sales dataset and the Day 2 valid batch. The expected output counts were obtained.

## 7. Evidence to capture

The following screenshots should be retained as project evidence:

1. Full KNIME workflow canvas.
2. Input flow-variable configuration.
3. Output flow-variable configuration.
4. Initial `fact_sales` quality-status counts.
5. Day 2 valid-batch output counts.
6. Day 2 corrupted-batch rejected records.
7. Day 2 corrupted-batch review records.
8. Dimension validation results.
9. Output folder showing the eight generated CSV files.
10. Exported `.knwf` archive in the documentation folder.

## 8. Overall conclusion

The confirmed tests demonstrate that the workflow can process the initial datasets, handle a valid incremental sales batch and distinguish business-rule rejections from revenue discrepancies requiring review.

The Day 3 failure-test batch remains pending execution. The evidence and conclusions in this document are limited to the tests actually confirmed.
