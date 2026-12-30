# KNIME Rules Mapping

This table maps the nodes of `retail_data_prep.knwf` to the checks they implement and to the six data quality dimensions. The last column shows what enforces the rule when a batch runs through the pipeline.

## Sales (`fact_sales`)

| Node | Rule | Dimension | Effect in the pipeline |
|---|---|---|---|
| CSV Reader #1, String Manipulation (Multi Column) #208, String to Number #209 | Keys and measures are read as text, then converted. `1.0` becomes key `1`; a value that is not a number becomes empty | Validity | One unreadable value no longer stops the batch |
| Rule Engine #18 `business_check` | Empty sale, customer, store, product or date key → `MISSING_OR_INVALID_KEY` | Completeness | REJECT, row written to quarantine |
| Rule Engine #18 | Empty quantity, discount, revenue or unit price → `MISSING_OR_INVALID_MEASURE` | Completeness | REJECT |
| Duplicate Row Filter #210 and Rule Engine #18 | `sale_id` repeated in the batch → `DUPLICATE_SALE_ID`; the first row is kept | Uniqueness | REJECT |
| Rule Engine #18 | `quantity < 1` or fractional → `INVALID_QUANTITY` | Validity | REJECT |
| Rule Engine #18 | `discount_pct` outside 0 to 0.30 → `INVALID_DISCOUNT` | Validity | REJECT |
| Rule Engine #18 | `revenue <= 0` → `INVALID_REVENUE`; `unit_price <= 0` → `INVALID_UNIT_PRICE` | Validity | REJECT |
| Math Formula #10, #11 and Rule Engine #12 `revenue_check` | Difference with `quantity * unit_price * (1 - discount_pct)`, rounded to 6 decimals, above 0.02 | Accuracy | REVIEW, provisional. `dw.load_staged_batch` computes it again in exact arithmetic |
| Rule Engine #169 `quality_status` | Combines the two checks into PASS, REVIEW or REJECT | - | Routes the row (splitters #174 and #176) |
| Missing Value #9 | Missing-value inspection | Completeness | Profiling only. Enforced by #18 |
| Rule Engine #80, #83, #86 | Product, store and date keys exist in the dimensions | Consistency | Profiling only. Enforced by `staging.apply_sql_rules()` and the foreign keys |

The key checks (#80, #83, #86) produce indicator columns that do not feed node #169, so they never reject a row in KNIME. This is intended: the product file of `day2` holds 3 products, and 8 of its 20 valid sales use another one, already in the warehouse. `staging.apply_sql_rules()` applies these checks after staging because it knows the loaded keys. It also applies every rule of node #18 again, plus the time, the category of the product and the reuse of a sale number: PostgreSQL is the last gate.

The Joiners #24 and #27 match rows by RowID. They used `sale_id` before, which turned a sale present twice into eight rows and lost a sale without `sale_id`.

See [data quality rules](../07_governance_and_evidence/data_quality_rules.md).

## Dimensions

| Dataset | Node | Rule | Dimension |
|---|---|---|---|
| `dim_product` | Rule Engine #34 `product_check` | Name, category, subcategory and brand are present | Completeness |
| `dim_product` | Rule Engine #36 `price_check` | Positive cost and price, price above cost | Validity |
| `dim_product` | Duplicate Row Filter | Unique `product_key` and product name | Uniqueness |
| `dim_store` | Rule Engine #55 `store_type_check` | Type is Standard, Outlet or Flagship | Validity |
| `dim_store` | Rule Engine #63, #65 | Opening date is readable and not in the future | Validity, Timeliness |
| `dim_date` | Rule Engine #137, #140, #143, #147 | Year, month, day and `date_key` agree with the date | Consistency |
| `dim_date` | Rule Engine #166 `date_continuity_check` | No missing day | Completeness |

PostgreSQL enforces the same dimension rules with primary keys, `CHECK` constraints and the `dw.positive_amount` domain.
