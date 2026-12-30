# Handoff: analytics layer and dashboard

Installation and execution are in the [README](README.md). This page describes what the dashboard receives.

| Object of `analytics` | Rows | Grain | Used by page |
|---|---:|---|---|
| `mv_monthly_summary` | 24 | Month. Months without sales are included | 1, 2 |
| `mv_pareto_products` | 400 | Product | 3 |
| `mv_product_health_score` | 400 | Product | 4 |
| `mv_store_health_score` | 20 | Store | 5 |
| `v_data_quality_summary` | 4 | Batch | 6 |
| `v_pipeline_freshness` | 1 | Whole pipeline | 6 |
| `v_rejected_records_detail` | 9 | Quarantined row | 6 |

Row counts are those after `day1`, `day2`, `day2_corrupted` and `day3`.

**Two refreshes, in this order**

1. `CALL analytics.refresh_dashboard()` updates the four materialized views in one transaction. The pipeline does it after each load.
2. **Refresh** in Power BI Desktop imports the seven objects. This one is manual.

**Login for Power BI.** It must belong to `bi_analyst`, which only reads:

```sql
CREATE ROLE bi_user LOGIN IN ROLE bi_analyst;
\password bi_user
```

Measures and definitions: [dashboard guide](06_dashboard/dashboard_changes.md).
