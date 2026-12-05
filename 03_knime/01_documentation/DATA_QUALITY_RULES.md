# Data Quality Rules

## 1. Purpose

This document describes the data quality checks implemented in the KNIME workflow for the workshop datasets.

The rules are grouped by dataset. Results are reported only where execution was confirmed.

## 2. Calendar dimension: `dim_date`

| Check | Implementation / logic | Confirmed result |
|---|---|---|
| Missing values | Statistics and missing-value inspection | No missing values in inspected columns, except `holiday_name` |
| Year validity | Rule Engine: `year_check` | 731 OK |
| Month validity | Rule Engine: `month_check` | 731 OK |
| Day validity | Rule Engine: `day_check` | 731 OK |
| Date key consistency | Compare `calculated_date_key` with `date_key` | 731 OK |
| Date parsing | String to Date&Time | 731 parsed, no conversion failures |
| Date continuity | Sort, Lag Column, Date&Time Difference and Rule Engine | 1 FIRST_ROW, 730 OK, 0 DATE_GAP |
| Sales foreign key | Match `fact_sales.date_key` against `dim_date` | 43,900 OK |

### Special treatment: `holiday_name`

The 709 missing values in `holiday_name` are expected for dates that are not holidays. They are semantically meaningful and should not be replaced blindly.

The `weekday_check` was not executed and is therefore not reported as validated.

## 3. Product dimension: `dim_product`

| Check | Implementation | Confirmed result |
|---|---|---|
| Missing-value inspection | Statistics / Missing Value | No missing values |
| Primary-key uniqueness | Duplicate Row Filter on `product_key` | 400 unique rows |
| Text standardization | String Manipulation with `strip()` on product name, category, subcategory and brand | Cleaned columns generated |
| Product validation | Rule Engine: `product_check` | 400 OK |
| Price validation | Rule Engine: `price_check` | 400 OK |
| Product-name uniqueness | Duplicate Row Filter on `product_name_clean` | 400 unique rows |
| Sales foreign key | Match `fact_sales.product_key` against `dim_product` | Validated |

The workflow also generates product distribution and profitability analyses.

## 4. Store dimension: `dim_store`

| Check | Implementation / logic | Confirmed result |
|---|---|---|
| Missing-value inspection | Missing Value | 0 missing values |
| Primary-key uniqueness | Duplicate Row Filter | 20 unique rows |
| Text standardization | `strip()` on store name, city, region and store type | Cleaned columns generated |
| Store type validity | Rule Engine: `store_type_check` | 20 OK |
| Opening-date parsing | String to Date&Time | 20 valid dates |
| Opening-date validity | Rule Engine: `opening_date_check` | 20 OK |
| Future opening dates | Date&Time Difference and Rule Engine | 20 OK |
| Store-name uniqueness | Duplicate Row Filter on `store_name_clean` | 20 unique rows |
| Sales foreign key | Match `fact_sales.store_key` against `dim_store` | Validated |

Store type validation uses the following accepted values:

```text
Standard
Outlet
Flagship
```

The future-date check uses the calculated number of days since opening. Negative values are classified as `FUTURE_DATE`.

## 5. Sales fact table: `fact_sales`

### 5.1 Missing values and time parsing

- Missing Value node: no missing values detected in the inspected dataset.
- `time_of_day` is converted into a Date&Time field named `time_of_day_parsed`.
- The parsing format is `HH:mm:ss`.
- The initial dataset produced no time conversion failures.

### 5.2 Business validation

The `business_check` Rule Engine applies these conditions in order:

```text
$quantity$ <= 0 => "INVALID_QUANTITY"
$quantity_decimal$ > 0 => "INVALID_QUANTITY"
$discount_pct$ < 0 OR $discount_pct$ > 0.30 => "INVALID_DISCOUNT"
$revenue$ <= 0 => "INVALID_REVENUE"
$unit_price$ <= 0 => "INVALID_UNIT_PRICE"
TRUE => "OK"
```

`quantity_decimal` is calculated as:

```text
quantity_decimal = quantity - floor($quantity$)
```

This detects fractional quantities.

### 5.3 Revenue consistency

The expected revenue is calculated as:

```text
calculated_revenue = quantity * unit_price * (1 - discount_pct)
```

The absolute difference is:

```text
revenue_difference = abs(revenue - calculated_revenue)
```

The `revenue_check` rule is:

```text
$revenue_difference$ > 0.02 => "REVIEW"
TRUE => "OK"
```

A REVIEW result flags a discrepancy for investigation. It does not automatically mean the record is invalid.

### 5.4 Final quality classification

The `quality_status` Rule Engine applies:

```text
$business_check$ != "OK" => "REJECT"
$revenue_check$ = "REVIEW" => "REVIEW"
TRUE => "PASS"
```

Business-rule failures take priority over revenue review.

### 5.5 Referential integrity

The workflow checks sales references against:
- `dim_product.product_key`
- `dim_store.store_key`
- `dim_date.date_key`

The initial dataset produced 43,900 successful date-key matches. Product-key and store-key checks were also executed and validated.

The customer-key relationship is outside this component's scope.

## 6. Quality status interpretation

| Status | Meaning | Treatment |
|---|---|---|
| PASS | No implemented check identified an issue | Export to `fact_sales_pass.csv` |
| REVIEW | Revenue discrepancy requires investigation | Preserve in `fact_sales_review.csv` |
| REJECT | Business rule violation | Export to `rejected_records.csv` |

`validated_records.csv` contains both PASS and REVIEW records. It excludes REJECT records.

## 7. Validation boundaries

This document does not claim that every possible data quality rule has been implemented. It documents the checks present in the workflow and the execution results that have been confirmed.

In particular:
- No customer foreign-key validation is claimed.
- Missing holiday names are not treated as errors.
- REVIEW records are preserved.
- A check that was not executed is not presented as passed.
