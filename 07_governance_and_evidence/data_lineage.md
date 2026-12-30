# Data lineage

## 1. Path of a batch

| Step | Writes | Trace |
|---|---|---|
| Delivery | `02_data/raw/<batch>/*.csv`, never modified | The files |
| `run_knime` | `processed/<batch>/`, `quarantine/<batch>/` | `batch_manifest.json`: size and SHA-256 of each file |
| `load_staging` | `staging.stg_*` | `staging.stg_batch`: batch, run token, time |
| `run_dq_checks` | Faulty rows set to `REJECT` | `audit.dq_checks_log` |
| `load_dw` | `dw.*` | `audit.etl_run_log`, `rejected_records`, `dim_change_audit`, `fact_change_audit` |
| `refresh_dashboard` | `analytics.mv_*` | `audit.dashboard_refresh_log` |
| Refresh in Power BI, by hand | Data in the `.pbix` file | `read_at`, shown as *Imported in Power BI At* |

`source_row` follows a sale from its line in the raw file to staging and quarantine.

## 2. From the raw column to the indicator

| Indicator | Raw columns | KNIME | PostgreSQL load | View | Power BI measure |
|---|---|---|---|---|---|
| Total revenue | `revenue` | Text to number | `safe_numeric`, `> 0` | `sum(revenue)` by month | `Total Revenue` |
| Gross profit | `revenue`, `quantity`, `dim_product.unit_cost` | Text to number | Same; current cost (SCD 1) | `sum(revenue - quantity * unit_cost)` | `Gross Profit` |
| Gross margin | Same | - | - | - | `Gross Margin %` = profit / revenue |
| Sales, units | `sale_id`, `quantity` | Duplicates marked | Unique key, whole number | `count`, `sum` | `Sales`, `Units Sold` |
| Growth, 3-month average, revenue since January | `revenue`, `date_key` | - | Foreign key to `dim_date` | `LAG`, `AVG`, `SUM` over a complete calendar | One month at a time |
| Pareto class | `revenue`, `product_key` | - | Foreign key to `dim_product` | Cumulative share before the product: 80 %, 95 % | `Class A Products` |
| Product health | `revenue`, `unit_cost` | - | `quality_status` | 45 % revenue rank, 35 % margin rank, 20 % without alert | `Product Health Score` |
| Store health | `revenue`, `store_key` | - | `quality_status` | 50 % revenue rank, 30 % average sale rank, 20 % without alert | `Store Health Score` |
| Sales to review | `quantity`, `unit_price`, `discount_pct`, `revenue` | Provisional status | Final status, exact arithmetic | `count` | `Warehouse Sales to Review` |
| Quarantined rows | All | Rejected rows | Rejected rows with a reason | `v_rejected_records_detail` | `Quarantined Rows` |

## 3. Three rows followed to the end

| Stage | Sale 43902, normal | Sale 1426, limit case | Sale 43923, rejected |
|---|---|---|---|
| Raw file | `day2`: 2 × 36.99, discount 0.05, revenue 70.28 | `day1`: 6 × 47.44, discount 0, revenue 284.66 | `day2_corrupted`: quantity 1.5, price 84.99, revenue 127.49 |
| Computed revenue | 70.281 | 284.64 | - |
| Difference | 0.001 | 0.02 exactly | - |
| Status | `PASS` | `PASS` (before the correction: `REVIEW`) | `REJECT`, `INVALID_QUANTITY` |
| Stored in | `dw.fact_sales` | `dw.fact_sales` | `audit.rejected_records`, line 3 |
| Seen in | Revenue of December 2025 | Revenue of its month | Page 6, quarantine table |

## 4. Totals followed to the end

| Figure | Raw files, accepted rows | `dw` | `analytics` |
|---|---:|---:|---:|
| Sales | 43,923 | 43,923 | 43,923 |
| Revenue | 2,470,845.67 | 2,470,845.67 | 2,470,845.67 |
| Gross profit | 802,802.72 | 802,802.72 | 802,802.72 |

All figures: [kpi_reconciliation.txt](execution_evidence/kpi_reconciliation.txt). The dashboard shows the same values: [page 1](screenshots/dashboard_1_executive_overview.png).
