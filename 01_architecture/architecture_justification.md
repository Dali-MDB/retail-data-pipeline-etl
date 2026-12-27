# Architecture Justification — Reliable Retail Data Pipeline (Workshop #02)

## 1. Executive Summary

This architecture upgrades Workshop #01's static Retail Sales & Product Profitability Analytics SQL scripts into an **automated, governed, ACID-compliant, and auditable end-to-end data pipeline**.

**End-to-End Pipeline Flow:**
```text
02_data/raw/ (day1, day2, day3 CSV batches)
  ──▶ KNIME Analytics Platform (Visual Cleaning, DQ Rules, Quarantine Split)
  ──▶ 02_data/processed/ & 02_data/quarantine/rejected_records.csv
  ──▶ Apache Airflow (Local Native Orchestrator — WSL2 Ubuntu 24.04)
  ──▶ PostgreSQL 17/18 4-Schema Warehouse (staging ──▶ dw ──▶ analytics + audit)
  ──▶ Power BI Desktop (Enhanced Analytics + Data Governance & Freshness Page)
```

---

## 2. Course-Aligned Architectural Decisions

| Course Module | Concept Applied | Implementation in This Project |
|---|---|---|
| **[08] Modern Integration** | Physical Integration (RDW) & Batch Ingestion | Centralized PostgreSQL star-schema warehouse (`retail_dw`) chosen over Linked DBs/Federation for fast OLAP queries (<1 ms indexed scans) and reproducible historical state. |
| **[07] Collection to Storage** | Relational + JSONB Hybrid Storage | Strongly typed star-schema tables in `dw.*` paired with `jsonb` columns in `audit.rejected_records` (`payload`) and `audit.dim_change_audit` (`old_values`, `new_values`) for flexible schema-evolution and full audit provenance. |
| **[06] Data Quality & Governance** | Layered DQ, Custom Domains, CHECKs, Triggers, RBAC & RLS | `dw.positive_amount` domain, multi-column `CHECK` constraints on `dw.fact_sales` and `dw.dim_*`, `AFTER UPDATE` audit trigger on `dw.dim_product`, least-privilege RBAC roles (`etl_service`, `bi_analyst`, `store_manager`, `auditor`), and Row-Level Security (RLS) on `dw.dim_store` and `dw.fact_sales`. |
| **[05] Data Wrangling with PL/pgSQL** | Stored Procedures, Triggers, Set-Based Ops, Exception Handling | Set-based procedure `dw.load_staged_batch(text, boolean)` performing idempotent SCD Type 1 updates and transactional fact inserts with input fingerprinting and structured exception handling. |
| **[05] Concurrent Access & Transactions** | ACID Properties, Atomicity, Recovery & Rollback | Explicit transaction boundaries per batch load, `audit.record_failed_load(...)` for out-of-band failure recording, and runnable rollback proof in `04_database/07_transaction_rollback_demo.sql`. |

---

## 3. Why a Relational Data Warehouse (PostgreSQL) Over Alternatives?

Following the course **Architecture Decision Framework**, we evaluated four architectural patterns against our actual workload (~44,000 sales rows, 3 dimensions, daily batch cadence, 4-person student team, local deployment):

| Criterion | Linked DBs / Federation | **PostgreSQL RDW + JSONB (Chosen)** | Data Lakehouse (Delta/Iceberg) | Data Mesh / Fabric |
|---|---|---|---|---|
| **Query Latency (OLAP)** | High (network joins) | **Sub-millisecond indexed scans** (`0.368 ms` on `fact_sales_date_idx`) | Moderate (cold start / JVM overhead) | Variable (federated) |
| **ACID & Integrity** | Weak across sources | **Native PK/FK/CHECK/DOMAIN + transactions** | Good (file-level ACID) | Hard to enforce globally |
| **Semi-Structured Audit Data** | Limited | **Native `JSONB` payloads** | Strong (Parquet/JSON) | Domain-dependent |
| **Governance (RBAC / RLS)** | Fragmented | **Built-in roles, `SECURITY DEFINER`, RLS** | Requires catalog/engine layer | Complex federated IAM |
| **Operational Complexity** | Low setup, fragile runtime | **Low — single local instance** | High (Spark/MinIO/catalog) | Very High (org-scale) |
| **Fit for <100K-Row Prototype** | Poor for historical analytics | **Optimal — right-sized** | Over-engineered | Severely over-engineered |

**Verdict:** For a sub-100K-row analytical workload requiring strong transactional integrity, auditability, and sub-second BI refreshes, a centralized PostgreSQL RDW with hybrid `JSONB` audit storage provides the best balance of rigor, performance, and simplicity.

---

## 4. Alignment with the Medallion Architecture

Our 4-schema PostgreSQL warehouse maps cleanly to the Medallion pattern:

- **Bronze (`02_data/raw/` & `staging.*`)** — Raw CSV batches and untyped/lightly-typed staging tables (`stg_fact_sales` stores `text` columns so malformed rows can be inspected and quarantined rather than crashing ingestion).
- **Silver (`02_data/processed/`, `02_data/quarantine/` & `dw.*`)** — Cleaned, standardized, validated data conforming to custom domains, foreign keys, `CHECK` constraints, and SCD Type 1 updates, with failed records isolated in `audit.rejected_records`.
- **Gold (`analytics.*`)** — Pre-aggregated, refreshable materialized views (`mv_monthly_summary`, `mv_pareto_products`, `mv_product_health_score`, `mv_store_health_score`) and live governance views (`v_data_quality_summary`, `v_pipeline_freshness`, `v_rejected_records_detail`) powering Power BI.
- **Governance Plane (`audit.*`)** — Cross-cutting observability tables (`etl_run_log`, `dq_checks_log`, `rejected_records`, `dim_change_audit`, `failed_loads`, `store_manager_store`).

---

## 5. Tool Selection Rationale

1. **KNIME Analytics Platform (Visual Data Prep & DQ Gate):** Enables non-destructive visual profiling, whitespace/case standardization, date/time parsing, rule-based routing (`PASS` / `REVIEW` / `REJECT`), and reproducible headless execution via Flow Variables and Batch Executor CLI.
2. **Apache Airflow (Local Native Orchestrator):** Replaces fragile manual script execution with a versioned DAG (`retail_etl_pipeline`), explicit task dependencies, retry policies, failure callbacks, and observable run history.
3. **PostgreSQL 17/18 (Storage, Governance & Compute):** Combines ACID reliability, declarative constraints, PL/pgSQL set-based procedures, `JSONB` auditability, RBAC/RLS, and window-function materialized views in a single open-source engine.
4. **Power BI Desktop (Consumption Layer):** Connects strictly to the `analytics` schema using the least-privilege `bi_analyst` role, offloading heavy rolling/Pareto/ranking calculations to PostgreSQL materialized views and surfacing live pipeline health.

---

## 6. Key Verified Evidence

- **Batches:** `day1` (initial: 731 dates, 400 products, 20 stores, 43,900 sales — 43,647 `PASS`, 253 `REVIEW`, 0 `REJECT`) + `day2` (incremental: +20 valid sales → **43,920 total sales**; corrupted test run adds 2 `REVIEW` sales and quarantines 6 `REJECT` rows → 43,922 sales in full test matrix).
- **SCD Type 1 Audit (`audit.dim_change_audit`):** 3 tracked product price updates (`product_key=1`: `10.99 → 11.49`, `product_key=2`: `34.99 → 36.99`, `product_key=3`: `80.99 → 84.99`).
- **Query Optimization (`04_database/08_query_optimization.sql`):** Sargable predicate `date_key = 20250115` achieved an Index Scan (`4` shared buffers, `0.368 ms`–`0.609 ms`) versus a non-sargable `date_key + 0 = 20250115` Sequential Scan (`666`–`667` buffers, `3.490 ms`–`16.515 ms`).
- **Atomicity & RBAC:** Verified via `04_database/07_transaction_rollback_demo.sql` and `04_database/09_access_control_demo.sql`.

*(See [`architecture_diagram.png`](architecture_diagram.png) for the visual end-to-end architecture diagram.)*
