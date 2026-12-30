# Data quality rules

Each rule has one place that decides (**bold**). The other place applies it earlier, or as a last protection.

| Result | Meaning | What happens |
|---|---|---|
| `PASS` | No rule found a problem | Loaded |
| `REVIEW` | The reported revenue does not match the computed one | Loaded and counted. Someone must look at it |
| `REJECT` | The row cannot be trusted | Not loaded. Kept in `audit.rejected_records` with its reason, line and original values |

The first reason found, in the order below, is the one recorded. `REJECT` always wins over `REVIEW`.

Test numbers refer to the [test results](../tests/results.md).

## 1. Sales

Dataset `fact_sales`. KNIME = node #18 `business_check` unless noted. SQL = `staging.apply_sql_rules()`. Constraint = on `dw.fact_sales`.

| ID | Objective | Condition for rejection | Applied by | Reason | Example → result | Test |
|---|---|---|---|---|---|---|
| S01 | Each sale can be identified and linked | A key is empty, not a whole number, or `sale_id` / `customer_key` ≤ 0 | KNIME, **SQL**, `NOT NULL`, `CHECK` | `MISSING_OR_INVALID_KEY` | `product_key` empty → rejected. `1.0` → key 1, accepted | T14 |
| S02 | The amounts can be computed | Quantity, discount, revenue or price is empty, not a number, `NaN`, infinite or too large | KNIME, **SQL**, `NOT NULL` | `MISSING_OR_INVALID_MEASURE` | revenue `abc` → rejected | T15, T22 |
| S03 | A sale is counted once | `sale_id` already seen in the batch, compared as a number | KNIME #210, **SQL**, primary key | `DUPLICATE_SALE_ID` | 3 identical lines → 1 accepted, 2 rejected | T11, T12, T13 |
| S04 | Whole products are sold | Quantity below 1 or fractional | KNIME, **SQL**, `integer`, `CHECK` | `INVALID_QUANTITY` | `1.5` → rejected | T19 |
| S05 | Discounts respect the policy | Outside 0 to 0.30 | KNIME, **SQL**, `CHECK` | `INVALID_DISCOUNT` | `0.35` → rejected | T20 |
| S06 | Prices are real | `unit_price` ≤ 0 | KNIME, **SQL**, domain | `INVALID_UNIT_PRICE` | `0` → rejected | T20 |
| S07 | Revenue is real | `revenue` ≤ 0 | KNIME, **SQL**, domain | `INVALID_REVENUE` | `0` → rejected | T20 |
| S08 | The time exists | Not a time of day | **SQL**, `time` type | `INVALID_TIME` | `25:88:00` → rejected | T21 |
| S09 | The product, store and date exist | Key in neither the batch nor the warehouse | **SQL**, foreign keys | `ORPHAN_PRODUCT_KEY`, `ORPHAN_STORE_KEY`, `ORPHAN_DATE_KEY` | product 99999 → rejected | T26, T27, T28 |
| S10 | The category agrees with the product | Different from the category of the product, for new and corrected sales | **SQL** | `CATEGORY_MISMATCH` | `Home` for a Grocery product → rejected | T25 |
| S11 | A number means one sale | Known `sale_id`, other customer, store, product or date | **SQL**, load procedure | `SALE_ID_REUSED` | Sale 43901 of `day3` → rejected | T07, T32e |
| S12 | Old files do not erase corrections | Equal to a version already replaced | **SQL**, load procedure | `STALE_SALE_VERSION` | Old revenue sent again → rejected, unless `--allow-revert` | T32d |
| S13 | Reported and computed revenue agree | `abs(revenue - quantity * unit_price * (1 - discount_pct)) > 0.02` | KNIME #12 (provisional), **`dw.load_staged_batch`**, `CHECK` | Not rejected: `REVIEW` | Difference 0.02 → `PASS`; 0.021 → `REVIEW` | T23, T24 |

**S13 in detail.** Sale 1426 has 6 × 47.44 = 284.64 and a reported revenue of 284.66. The difference is exactly 0.02, so it passes. Floating-point arithmetic gives 0.020000000000038654 and sent it to review, with 102 other sales. PostgreSQL now computes with `numeric` and without rounding: 150 sales of `day1` are `REVIEW`, not 253. The limit did not change.

**A row with false calculated fields** (revenue 999.99, calculated 11.49, difference 0, `PASS`) enters the warehouse as `REVIEW` with its real difference, because the load ignores the calculated fields of the file (T24).

## 2. Dimensions

A faulty dimension row stops the whole batch: a sale could depend on it.

| ID | Dataset | Condition | Applied by |
|---|---|---|---|
| D01 | `dim_date` | Unique key; year, month, day and key agree with the date | KNIME (profiling), **constraints of `dw.dim_date`** |
| D02 | `dim_date` | No missing day | KNIME #166 (profiling), demo 10 (recursive CTE) |
| D03 | `dim_product` | Unique key; name, category, subcategory and brand are not empty | KNIME (profiling), **constraints of `dw.dim_product`** |
| D04 | `dim_product` | Cost and price above 0 | KNIME #36 (profiling), **domain `dw.positive_amount`** |
| D05 | `dim_product` | A price version already replaced does not come back | **`dw.load_staged_batch`** (`RP003`) |
| D06 | `dim_store` | Unique key; type is Standard, Outlet or Flagship; valid opening date | KNIME (profiling), **constraints of `dw.dim_store`** |

*Profiling* means that the KNIME node shows the problem but does not change the exported rows. `holiday_name` is empty for 709 dates. This is normal: they are not holidays.

## 3. Quality gate of the batch

`run_dq_checks.py` first applies the rules above, then runs nine checks on the accepted rows and writes the results in `audit.dq_checks_log`.

`non_empty_staging_sales`, `null_keys_fact_sales`, `non_positive_amounts_or_qty`, `duplicate_sale_id_in_batch`, `ri_date_key`, `ri_product_key`, `ri_store_key`, `valid_time_and_category`, `valid_quality_status`.

One failed check stops the run before the warehouse. The gate can pass while the batch has rows in quarantine: this is its purpose.

## 4. Results on the project data

| Batch | Delivered | Accepted | To review | Rejected |
|---|---:|---:|---:|---|
| `day1` | 43,900 | 43,900 | 150 | 0 |
| `day2` | 20 | 20 | 0 | 0 |
| `day2_corrupted` | 8 | 2 | 2 | 6: S04 three times, S05 twice, S07 once |
| `day3` | 4 | 1 | 0 | 3: S01, S04, S11 |

## 5. Not checked

- **Customers.** No customer file is supplied. Customer 2001 of `day3` is new to the data, but nothing says that it is wrong: the sale is accepted.
- **Weekday names** of `dim_date`: the KNIME node exists but was not run.
