# Dashboard: changes and definitions

File: `retail_analytics_v2.pbix`. Source: schema `analytics` of `retail_dw`, Import mode.

## 1. Compared with Workshop #01

| Point | Workshop #01 | Workshop #02 |
|---|---|---|
| Source | Static CSV files | Seven PostgreSQL objects, fed only by validated data |
| Calculations | In the report | Window functions in SQL, one definition for everyone |
| Trends | Monthly totals | Growth, 3-month average, revenue since January |
| Products | Totals | Pareto classes, health score |
| Data quality | Not shown | Status, quarantine with reasons, sales to review, dates of load and refresh |

## 2. Pages

| Page | Question | Screenshot |
|---|---|---|
| 1. Executive Overview | How much do we sell and earn? | [1](../07_governance_and_evidence/screenshots/dashboard_1_executive_overview.png) |
| 2. Monthly Trends & Growth | Is it growing? | [2](../07_governance_and_evidence/screenshots/dashboard_2_monthly_trends.png) |
| 3. Pareto Product Concentration | Which products make 80 % of the revenue? | [3](../07_governance_and_evidence/screenshots/dashboard_3_pareto.png) |
| 4. Product Health | Which products need attention? | [4](../07_governance_and_evidence/screenshots/dashboard_4_product_health.png) |
| 5. Store Health | Which stores need attention? | [5](../07_governance_and_evidence/screenshots/dashboard_5_store_health.png) |
| 6. Data Governance & Freshness | Can these figures be trusted, and are they current? | [6](../07_governance_and_evidence/screenshots/dashboard_6_data_governance.png) |

## 3. Corrections in this version

| Before | Now |
|---|---|
| Two tables linked by `total_revenue`, an amount | One relationship, on `product_key`, one direction |
| Pareto classes imported before the rule was corrected | Classes of the current SQL: 96 A, 135 B, 169 C |
| Revenue shown twice in a visual | Once |
| No quarantined row visible | 9 rows with reasons |
| Hidden automatic date tables | Removed |
| "Orders" | "Sales": the source has no basket number |

## 4. Definitions

| Measure | Definition | Can it be added up? |
|---|---|---|
| Total Revenue, Gross Profit, Sales, Units Sold | Sums. Profit uses the current product cost | Yes |
| Gross Margin % | Total profit / total revenue | No. Computed again for each selection |
| Average Sale Value | Total revenue / number of sales | No |
| Growth vs Previous Month %, 3-Month Average | From SQL, for one month | No. Blank for several months |
| Revenue Since January | Running total of the year | Not over time: the value at the end of the month |
| Customers in the Month | Distinct `customer_key` in one month. The key is not validated | No. The same customer buys in several months |
| Quarantine Rate % | Rejected rows / delivered rows | No |

**Growth and average** use a complete calendar: a month without sales counts as 0 and is not skipped. For the first two months, the average uses the months that exist.

**Pareto class.** Products are sorted by revenue, then by key. A product is in class A if the products **before** it make less than 80 % of the revenue; in class B below 95 %; otherwise C. The product that crosses the limit is therefore included in the class. Product 146 is the last of class A (rank 96, cumulative 80.06 %). Product 273 is the last of class B (rank 231, 95.02 %).

**Health score**, from 0 to 100: 70 and more is *Healthy*, 40 and more is *Watch*, below is *At risk* in the tier column.

| Score | Weights |
|---|---|
| Product | 45 % revenue rank, 35 % margin rank, 20 % share of sales without alert |
| Store | 50 % revenue rank, 30 % average sale rank, 20 % share of sales without alert |

The weights are a choice of the team. The score compares products with each other; it is not a forecast. A product without sales gets *No data* and no score.

**Status** of page 6: see the [database guide](../04_database/README.md#status-shown-on-the-dashboard).

### DAX of the main measures

Read from the model of the delivered file, which holds 49 measures. The windows, ranks and scores are computed in SQL; DAX only adds up or divides.

| Measure | DAX |
|---|---|
| Total Revenue | `SUM(mv_monthly_summary[total_revenue])` |
| Gross Profit | `SUM(mv_monthly_summary[gross_profit])` |
| Gross Margin % | `100 * DIVIDE([Gross Profit], [Total Revenue])` |
| Sales | `SUM(mv_monthly_summary[total_orders])` |
| Units Sold | `SUM(mv_monthly_summary[total_units])` |
| Average Sale Value | `DIVIDE([Total Revenue], [Sales])` |
| Growth vs Previous Month % | `IF(HASONEVALUE(mv_monthly_summary[year_month]), SUM(mv_monthly_summary[mom_revenue_growth_pct]))` |
| Revenue, 3-Month Average | `IF(HASONEVALUE(mv_monthly_summary[year_month]), SUM(mv_monthly_summary[rolling_3m_avg_revenue]))` |
| Revenue Since January | `IF(HASONEVALUE(mv_monthly_summary[year_month]), SUM(mv_monthly_summary[ytd_cumulative_revenue]))` |
| Customers in the Month | `IF(HASONEVALUE(mv_monthly_summary[year_month]), SUM(mv_monthly_summary[unique_customers]))` |
| Class A Products | `CALCULATE([Products], mv_pareto_products[pareto_tier] = "A (Top 80%)") + 0` |
| Class A Share of Revenue | `100 * DIVIDE(CALCULATE([Pareto Revenue], mv_pareto_products[pareto_tier] = "A (Top 80%)"), CALCULATE([Pareto Revenue], REMOVEFILTERS(mv_pareto_products[pareto_tier])))` |
| Product Health Score | `IF(HASONEVALUE(mv_product_health_score[product_key]), SUM(mv_product_health_score[health_score]))` |
| Quarantine Rate % | `100 * DIVIDE([Rows Rejected], [Rows Delivered])` |
| Pipeline Status | `MAX('analytics v_pipeline_freshness'[pipeline_status])` |
| Imported in Power BI At | `FORMAT(MAX('analytics v_pipeline_freshness'[read_at]), "yyyy-mm-dd hh:nn")` |

## 5. Values to check

After the four batches:

| Figure | Value |
|---|---:|
| Revenue | 2,470,845.67 |
| Gross profit, margin | 802,802.72, 32.49 % |
| Sales, units | 43,923, 69,278 |
| Average sale | 56.25 |
| Class A share of revenue | 80.06 % |
| Sales to review | 152 |
| Quarantine | 9 of 43,932 rows, 0.02 % |

The same figures computed from the raw files, the warehouse and the views: [kpi_reconciliation.txt](../07_governance_and_evidence/execution_evidence/kpi_reconciliation.txt).

## 6. Refresh

1. Run the pipeline. It refreshes the PostgreSQL views.
2. Open the report and click **Refresh**. Sign in with a login that belongs to `bi_analyst`.
3. If Power BI asks to approve a native query, click **Run**. These are the reads of the four materialized views.
4. Page 6 shows two times: *Views refreshed* (PostgreSQL) and *Imported in Power BI*. The second must be the later one.

**State of the delivered file.** It holds the real result of the four batches, run with KNIME on a test server. These rows were copied into the model, then the PostgreSQL source was restored. The file has therefore **not yet been refreshed through its own connection** (`localhost:5432`, `retail_dw`): do step 2 once and save.
