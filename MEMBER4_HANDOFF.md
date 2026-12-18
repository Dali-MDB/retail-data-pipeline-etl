# Member 4 Handoff — Setup Guide, Analytics Layer & Remaining Deliverables

The KNIME preparation (`03_knime/`), Apache Airflow orchestration (`05_airflow/`, `day1` and `day2`), PostgreSQL warehouse (`04_database/`), RBAC/RLS policies, and `analytics` serving layer are **complete and verified** on branch `feat/day2-workflow`.

---

## 1. How to Set Up & Run Our Part on Your Machine

Choose **Option A** if you only need the PostgreSQL warehouse populated for Power BI and report screenshots, or **Option B** if you want to run the full WSL2 Airflow + Windows KNIME pipeline end-to-end.

### Option A — Quick Database Setup (No KNIME or Airflow Required)

Because the processed CSV exports ([02_data/processed/day1/](02_data/processed/day1), [02_data/processed/day2/](02_data/processed/day2)) and quarantine file ([02_data/quarantine/rejected_records.csv](02_data/quarantine/rejected_records.csv)) are already committed in the repository, you can populate `retail_dw` directly with Python + PostgreSQL (PostgreSQL 14+ and `psql` required):

1. **Pull the branch and install Python dependencies:**
   ```powershell
   git checkout feat/day2-workflow
   git pull origin feat/day2-workflow
   python -m venv venv
   .\venv\Scripts\Activate.ps1
   pip install psycopg2-binary python-dotenv
   ```

2. **Create `.env` from [`.env.example`](.env.example)** and set your local PostgreSQL credentials (`PGHOST=127.0.0.1`, `PGPORT=5432`, `PGDATABASE=retail_dw`, `PGUSER=postgres`, `PGPASSWORD=...`, plus the matching `PG_HOST`/`PG_PORT`/`PG_DB`/`PG_USER`/`PG_PASSWORD` keys).

3. **Initialize schemas, tables, procedures, and RBAC/RLS:**
   ```powershell
   $env:PGHOST = "127.0.0.1"
   $env:PGPORT = "5432"
   $env:PGUSER = "postgres"
   createdb retail_dw

   $env:PGDATABASE = "retail_dw"
   Get-ChildItem 04_database/0[0-4]_*.sql | Sort-Object Name | ForEach-Object {
       psql -X -v ON_ERROR_STOP=1 -f $_.FullName
       if ($LASTEXITCODE -ne 0) { throw "Failed in $($_.Name)" }
   }
   psql -X -v ON_ERROR_STOP=1 -f 04_database/06_rbac_and_rls.sql
   ```

4. **Load `day1` and `day2` into staging → DQ checks → DW:**
   ```powershell
   # Day 1 (initial)
   python 05_airflow/scripts/load_staging.py --batch day1 --include-quarantine
   python 05_airflow/scripts/run_dq_checks.py --batch day1
   psql -X -v ON_ERROR_STOP=1 -c "CALL dw.load_staged_batch('day1', true);"

   # Day 2 (incremental)
   python 05_airflow/scripts/load_staging.py --batch day2 --include-quarantine
   python 05_airflow/scripts/run_dq_checks.py --batch day2
   psql -X -v ON_ERROR_STOP=1 -c "CALL dw.load_staged_batch('day2', false);"
   ```

5. **Build the `analytics` views & verify:**
   ```powershell
   psql -X -v ON_ERROR_STOP=1 -f 04_database/05_analytics_views.sql
   psql -X -v ON_ERROR_STOP=1 -f 04_database/validation_queries.sql
   ```

### Option B — Full End-to-End Pipeline (WSL2 `Ubuntu-24.04` + Airflow + Windows KNIME)

1. **Prerequisites:** PostgreSQL 14+ on Windows (configured to accept connections from WSL2 via `listen_addresses` and `pg_hba.conf` if Postgres runs on Windows), KNIME Analytics Platform with the **NodePit Batch Executor** plugin, and WSL2 (`Ubuntu-24.04`) with Python 3.12 (`pip install -r requirements.txt`).
2. **Configure `.env`** with your Windows host IP reachable from WSL2 (`PGHOST` / `PG_HOST`), your WSL repo path (`PROJECT_ROOT=/mnt/.../retail-data-pipeline-etl`), and the WSL path to KNIME (`KNIME_BIN=/mnt/c/.../knime.exe`).
3. **Follow [05_airflow/README.md](05_airflow/README.md)** to source `.env` and export absolute `AIRFLOW_HOME`, `AIRFLOW__CORE__DAGS_FOLDER`, and `AIRFLOW__DATABASE__SQL_ALCHEMY_CONN` (run `airflow db migrate` if initializing a fresh metadata DB on your machine), then execute:
   ```bash
   airflow dags reserialize
   airflow dags test retail_etl_pipeline 2026-01-02
   airflow dags test retail_etl_pipeline 2026-01-03 --conf '{"batch": "day2"}'
   ```
4. **Apply or refresh the `analytics` views** in PowerShell after running the DAG:
   ```powershell
   psql -X -v ON_ERROR_STOP=1 -f 04_database/05_analytics_views.sql
   ```
   *(See [05_airflow/DEMO_RUNBOOK.md](05_airflow/DEMO_RUNBOOK.md) for the pre-presentation reset and live demo script.)*

---

## 2. Database Objects Ready for Power BI (`retail_dw` → `analytics` schema)

Connect Power BI Desktop to `localhost:5432` (or your host IP), database `retail_dw`, and query the `analytics` schema directly (all materialized views have unique indexes supporting `REFRESH MATERIALIZED VIEW CONCURRENTLY`):

| Object | Rows | Purpose |
|---|---:|---|
| `analytics.mv_monthly_summary` | `24` | Monthly revenue, cost, gross profit, margin %, `LAG` MoM growth %, 3-month rolling avg revenue, YTD cumulative revenue, and annual revenue rank |
| `analytics.mv_pareto_products` | `400` | Overall/category revenue ranks (`DENSE_RANK`), cumulative revenue share %, and Pareto tiers (`A (Top 80%)`, `B (80-95%)`, `C (95-100%)`) |
| `analytics.mv_product_health_score` | `400` | Composite health score from revenue/margin `PERCENT_RANK` and DQ pass rate (`Healthy`, `Watch`, `At Risk`), plus category health rank |
| `analytics.mv_store_health_score` | `20` | Composite store health score with regional and overall revenue rankings |
| `analytics.v_data_quality_summary` | `2` | Live DQ gate status and row counts per batch (`day1` and `day2`, both `PASS`) |
| `analytics.v_pipeline_freshness` | `1` | Latest batch (`day2`), total DW sales (`43,920`), `PASS` / `REVIEW` counts (`43,667` / `253`), dimension changes (`3`), failed loads (`0`), and status (`HEALTHY`) |

*(To demonstrate least-privilege BI access, grant a login role to `bi_analyst` per [04_database/06_rbac_and_rls.sql](04_database/06_rbac_and_rls.sql); `bi_analyst` has read access to `dw.*` and all six `analytics.*` objects.)*

---

## 3. Your Remaining Deliverables (Currently Empty / Stubs)

1. **Dashboard (`06_dashboard/`)**
   - [06_dashboard/retail_analytics_v2.pbix](06_dashboard/retail_analytics_v2.pbix) (`0` bytes) — build and connect the Power BI workbook to the `analytics` views above (plus DQ/quarantine visibility).
   - [06_dashboard/dashboard_changes.md](06_dashboard/dashboard_changes.md) (3 lines) — document what changed from v1 to v2 (window-function visuals, Pareto, health scores, Data Quality page).

2. **Governance & Data Dictionary (`07_governance_and_evidence/`)**
   - [07_governance_and_evidence/data_dictionary_v2.xlsx](07_governance_and_evidence/data_dictionary_v2.xlsx) (`0` bytes) — update with `staging`, `dw`, `audit`, and `analytics` schemas, columns, constraints, and DQ rules.

3. **Architecture, Report & Slides (`01_architecture/` & `08_report_and_presentation/`)**
   - [01_architecture/architecture_justification.md](01_architecture/architecture_justification.md) (3 lines) — expand why the team chose KNIME → Airflow → PostgreSQL (`staging` / `dw` / `audit` / `analytics`) → Power BI.
   - [08_report_and_presentation/Workshop02_Project_Report.pdf](08_report_and_presentation/Workshop02_Project_Report.pdf) (`0` bytes) — final report covering architecture, DQ checks, SCD Type 1 updates, RBAC/RLS, query optimization, and BI insights.
   - [08_report_and_presentation/Workshop02_Demo_Slides.pptx](08_report_and_presentation/Workshop02_Demo_Slides.pptx) (`0` bytes) — presentation deck.

---

## 4. Verified Numbers & Evidence to Cite

- **Batches loaded:**
  - `day1` (initial): `731` dates, `400` products, `20` stores, `43,900` sales (`43,647` `PASS`, `253` `REVIEW`, `0` `REJECT`).
  - `day2` (incremental): `+20` sales (`sale_id` `43901`–`43920`, all `PASS`) → **`43,920` total sales**.
- **SCD Type 1 updates (`audit.dim_change_audit`):**
  - `product_key=1`: `10.99` → `11.49`
  - `product_key=2`: `34.99` → `36.99`
  - `product_key=3`: `80.99` → `84.99`
- **DQ & Integrity ([04_database/validation_queries.sql](04_database/validation_queries.sql)):** `0` duplicate `sale_id`s, `0` orphan foreign keys, `0` revenue formula mismatches, `0` failed loads, `8/8` DQ checks `PASS` per batch.
- **Query Optimization ([04_database/08_query_optimization.sql](04_database/08_query_optimization.sql)):** `date_key + 0 = 20250115` Seq Scan (`16.515 ms`, `666` fact buffers) vs. `date_key = 20250115` Index Scan on `fact_sales_date_idx` (`0.609 ms`, `4` fact buffers).
- **Governance & Rollback Demos:** [04_database/07_transaction_rollback_demo.sql](04_database/07_transaction_rollback_demo.sql) and [04_database/09_access_control_demo.sql](04_database/09_access_control_demo.sql) both pass cleanly; see [07_governance_and_evidence/postgresql_validation.md](07_governance_and_evidence/postgresql_validation.md) and [07_governance_and_evidence/testing_evidence_knime.md](07_governance_and_evidence/testing_evidence_knime.md) for documented evidence.
