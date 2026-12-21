# Dashboard Changes & Power BI v2 Guide (`retail_analytics_v2.pbix`)

This document describes the upgrade from **Workshop #01 (`tpsgbd.pbix`)** to **Workshop #02 (`retail_analytics_v2.pbix`)**, powered exclusively by the PostgreSQL `analytics` schema under the least-privilege `bi_analyst` role.

---

## 1. Summary of Changes (v1 ──▶ v2)

| Area | Workshop #01 (v1) | Workshop #02 (v2) | Impact |
|---|---|---|---|
| **Data Source** | Static local CSV files | Live PostgreSQL `retail_dw` (`analytics.*` schema) | Eliminates manual CSV copying; guarantees single source of truth |
| **Access Control** | Unrestricted local files | Read-only `bi_analyst` role (RLS-aware) | Least-privilege BI consumption; zero write risk to DW |
| **Heavy Metrics** | Complex client-side DAX workarounds | Pre-computed PostgreSQL **Materialized Views** (CTEs + Window Functions) | Faster refresh, consistent definitions across tools, reproducible SQL |
| **Time Intelligence** | Basic monthly totals | `LAG()` MoM growth %, 3-month rolling average, YTD cumulative revenue, annual revenue rank | Deeper trend analysis with zero DAX fragility |
| **Product Analytics** | Flat revenue totals | `DENSE_RANK()` overall & per-category, cumulative Pareto % and Tier (`A / B / C`) | Instant focus on top 80% revenue drivers |
| **Health Scoring** | Ad-hoc SQL scripts | `mv_product_health_score` & `mv_store_health_score` (`PERCENT_RANK` + DQ pass rate) | Combines commercial performance with data quality |
| **Data Governance** | None (hidden bad rows) | Dedicated **Pipeline Health & Data Quality** page (`v_data_quality_summary`, `v_pipeline_freshness`, `v_rejected_records_detail`) | Exposes freshness, quarantine rate %, and rejected JSONB records for human review |

---

## 2. Analytics Schema Objects Consumed by Power BI

Connect Power BI Desktop to **PostgreSQL database** `retail_dw` on `localhost:5432` using a login granted membership in `bi_analyst`:

| Object | Type | Expected Rows | Key Columns |
|---|---|---:|---|
| `analytics.mv_monthly_summary` | Materialized View | `24` | `year_month`, `total_revenue`, `gross_profit`, `gross_margin_pct`, `mom_revenue_growth_pct`, `rolling_3m_avg_revenue`, `ytd_cumulative_revenue`, `revenue_rank_in_year`, `review_rows` |
| `analytics.mv_pareto_products` | Materialized View | `400` | `product_name`, `category`, `total_revenue`, `revenue_rank`, `category_revenue_rank`, `revenue_share_pct`, `cumulative_revenue_pct`, `pareto_tier` |
| `analytics.mv_product_health_score` | Materialized View | `400` | `product_name`, `category`, `total_revenue`, `margin_pct`, `pass_rate_pct`, `health_score`, `health_tier`, `category_health_rank` |
| `analytics.mv_store_health_score` | Materialized View | `20` | `store_name`, `city`, `region`, `store_type`, `total_revenue`, `avg_ticket`, `pass_rate_pct`, `health_score`, `health_tier`, `region_revenue_rank`, `overall_revenue_rank` |
| `analytics.v_data_quality_summary` | Live View | `2` | `batch_name`, `last_load_mode`, `last_loaded_at`, `last_accepted_rows`, `last_review_rows`, `last_rejected_rows`, `quarantine_rate_pct`, `dq_checks_passed`, `dq_checks_failed`, `dq_gate_status` |
| `analytics.v_pipeline_freshness` | Live View | `1` | `latest_batch_name`, `latest_load_mode`, `latest_loaded_at`, `hours_since_last_load`, `total_dw_sales`, `total_dw_pass_sales`, `total_dw_review_sales`, `total_quarantined_records`, `total_dim_changes`, `total_failed_loads`, `pipeline_status` |
| `analytics.v_rejected_records_detail` | Live View | `0`–`6`+ | `rejection_id`, `batch_name`, `sale_id`, `rejection_reason`, `store_key`, `product_key`, `date_key`, `raw_quantity`, `raw_discount_pct`, `raw_unit_price`, `raw_revenue`, `quarantined_at` |

---

## 3. Recommended Report Pages & Visuals

### Pages 1–5 (Enhanced Retail Analytics)
1. **Executive Overview:** KPI cards (`Total Revenue`, `Gross Profit`, `Gross Margin %`, `Total Orders`) + Combo chart (`total_revenue` vs. `rolling_3m_avg_revenue` and `mom_revenue_growth_pct`).
2. **Monthly Trends & Growth:** Line chart comparing `total_revenue` and `rolling_3m_avg_revenue`; bar chart of `mom_revenue_growth_pct`; YTD cumulative area chart.
3. **Pareto Product Concentration:** Combo chart sorted by `revenue_rank` showing `total_revenue` bars and `cumulative_revenue_pct` line with 80% / 95% reference lines; slicer on `pareto_tier` (`A (Top 80%)`, `B (80-95%)`, `C (95-100%)`).
4. **Product Health Score:** Scatter plot (`total_revenue` vs. `margin_pct`, colored by `health_tier`, sized by `pass_rate_pct`); ranked matrix using `category_health_rank`.
5. **Store Performance & Health:** Regional bar chart with `region_revenue_rank`, store scorecard table showing `health_score`, `avg_ticket`, `review_rows`, and `health_tier`.

### Page 6 (NEW — Data Governance & Pipeline Freshness)
Powered directly by `v_pipeline_freshness`, `v_data_quality_summary`, and `v_rejected_records_detail`:

- **KPI Cards (Top Row):**
  - `Pipeline Status` (`v_pipeline_freshness[pipeline_status]` → `HEALTHY`)
  - `Last Successful Run` (`v_pipeline_freshness[latest_loaded_at]`)
  - `Total DW Sales` (`v_pipeline_freshness[total_dw_sales]` → `43,920`)
  - `Quarantine Rate %` (`MAX(v_data_quality_summary[quarantine_rate_pct])`)
  - `Failed Loads` (`v_pipeline_freshness[total_failed_loads]` → `0`)
- **Batch Summary Matrix (`v_data_quality_summary`):** Shows `day1` (initial) vs. `day2` (incremental) with accepted, review, rejected counts, `quarantine_rate_pct`, and `dq_gate_status`.
- **Rejected Records by Reason (Bar Chart):** Axis = `rejection_reason`, Values = `COUNT(rejection_id)` from `v_rejected_records_detail`.
- **Human Review Quarantine Table (`v_rejected_records_detail`):** Columns = `batch_name`, `sale_id`, `rejection_reason`, `raw_quantity`, `raw_discount_pct`, `raw_revenue`, `quarantined_at` (extracted from PostgreSQL `JSONB` payload).

---

## 4. Minimal DAX Measures (Optional Convenience Wrappers)

Because complex window functions are computed in PostgreSQL, DAX stays clean and minimal:

```dax
Total Revenue = SUM(mv_monthly_summary[total_revenue])
Total Gross Profit = SUM(mv_monthly_summary[gross_profit])
Overall Margin % = DIVIDE([Total Gross Profit], [Total Revenue], 0)
Latest MoM Growth % =
    CALCULATE(
        MAX(mv_monthly_summary[mom_revenue_growth_pct]),
        LASTDATE(mv_monthly_summary[year_month])
    )
Quarantined Rows = COUNTROWS(v_rejected_records_detail)
```

---

## 5. How to Refresh / Rebuild `retail_analytics_v2.pbix` in Power BI Desktop

> **Note:** Power BI Desktop is a Windows GUI application and `.pbix` is a proprietary binary container; it cannot be generated programmatically without Power BI Desktop installed.

1. Run `04_database/05_analytics_views.sql` against `retail_dw` (after loading `day1` and `day2` per [`MEMBER4_HANDOFF.md`](../MEMBER4_HANDOFF.md)).
2. Create a read-only login for testing least-privilege BI access:
   ```sql
   CREATE ROLE bi_user LOGIN PASSWORD 'change_me';
   GRANT bi_analyst TO bi_user;
   ```
3. Open **Power BI Desktop** → **Get Data** → **PostgreSQL database**:
   - Server: `localhost:5432`
   - Database: `retail_dw`
   - Data Connectivity Mode: **Import**
   - Authenticate with `bi_user` and select all 7 objects in the `analytics` schema.
4. Build the 6 pages described in Section 3 (or rewire `tpsgbd.pbix` sources from CSVs to PostgreSQL).
5. Save as `06_dashboard/retail_analytics_v2.pbix`.
6. Capture `07_governance_and_evidence/screenshots/08_powerbi_refreshed_dashboard.png` showing the updated KPIs and Data Governance page.
