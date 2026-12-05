# PostgreSQL database engineering for Member 2

The warehouse uses `retail_dw` and the `staging`, `dw`, and `audit` schemas. Run the commands below from the repository root. The database setup runs once against a fresh database. The sample loads require PostgreSQL 14 or later, `psql`, and Python with the repository's `psycopg2-binary` dependency.

## 1. Set up the database

Set `PGHOST`, `PGPORT`, and `PGUSER` for your server and configure authentication with libpq, for example using a password file. Use an account that can create the database and objects for this setup.

```powershell
python -m pip install psycopg2-binary
createdb retail_dw
$env:PGDATABASE = "retail_dw"
Get-ChildItem 04_database/0[0-4]_*.sql | Sort-Object Name | ForEach-Object {
    psql -X -v ON_ERROR_STOP=1 -f $_.FullName
    if ($LASTEXITCODE -ne 0) { throw "Database setup failed in $($_.Name)" }
}
```

## 2. Load and validate Day 1

```powershell
python 04_database/load_batch.py --batch-name day1 --initial --dates 02_data/processed/day1/dim_date_processed.csv --products 02_data/processed/day1/dim_product_processed.csv --stores 02_data/processed/day1/dim_store_processed.csv --sales 02_data/processed/day1/validated_records.csv
psql -X -f 04_database/validation_queries.sql
```

Expected counts are 731 dates, 400 products, 20 stores, and 43,900 sales, including 43,647 PASS and 253 REVIEW. Run the initial loader against empty warehouse tables. Its count assertions abort the transaction if any of the Day 1 counts differ.

## 3. Load Day 2 and verify replay

```powershell
python 04_database/load_batch.py --batch-name day2-valid --products 02_data/raw/day2/dim_product_updates.csv --sales 02_data/processed/day2_valid/validated_records.csv
python 04_database/load_batch.py --batch-name day2-valid --products 02_data/raw/day2/dim_product_updates.csv --sales 02_data/processed/day2_valid/validated_records.csv
python 04_database/load_batch.py --batch-name day2-corrupted --sales 02_data/processed/day2_corrupted/validated_records.csv --rejected 02_data/quarantine/rejected_records.csv
psql -X -f 04_database/validation_queries.sql
psql -X -f 04_database/07_transaction_rollback_demo.sql
```

The valid batch adds 20 PASS sales and changes three product prices using Type 1 updates. An exact replay adds zero sales and makes zero product changes. The corrupted batch adds two REVIEW sales and quarantines six REJECT rows. The final warehouse contains 43,922 sales, including 255 REVIEW. The rollback demo forces a product foreign-key violation after a sale and a price change have been applied within the transaction. It asserts that the sale, price, staging, and audit changes were rolled back.

## File provenance

- `processed/day1/validated_records.csv` is the complete Day 1 `fact_sales_processed.csv` extracted from the supplied KNIME workflow archive. Its full contents qualify as validated because all 43,900 records are PASS or REVIEW. The three processed dimension files come directly from the supplied KNIME `output/` directory.
- `processed/day2_valid/validated_records.csv` is a **derived database fixture**. The supplied archive contains the raw batch and documents its 20 PASS results, while the saved sales outputs correspond to the corrupted run. The fixture keeps the original 20 records and mirrors the documented KNIME calculation and classification. The CLI accepts the actual valid export when available.
- `processed/day2_corrupted/validated_records.csv` and `quarantine/rejected_records.csv` are the actual KNIME outputs for the corrupted run. The product updates and Day 3 failure examples are the original inputs from the KNIME archive.

## Batch and orchestration contract

Provide a stable, unique `--batch-name` for each incoming batch. Use the same name and staged rows for retries. A retry records zero warehouse changes and preserves later product updates. Reusing a batch name with different rows raises an error. An exact existing sale under a new batch name is ignored, while a changed payload for an existing sale ID aborts that batch.

The loader accepts final KNIME sales headers by column name. It preserves `business_check`, `revenue_check`, `quality_status`, and the two revenue audit amounts. Sales with REJECT status go to `audit.rejected_records`. An invalid PASS or REVIEW row stops the load, including dimension changes and audit writes in the same transaction. Fact references are enforced for date, product, and store keys. The handoff supplies no customer dimension.

Airflow can invoke `load_batch.py` in one task and pass the exported CSV paths. A caller using its own PostgreSQL connection can use `load_batch(connection, ...)` with a dedicated connection, or implement the same transaction boundary around staging and `CALL dw.load_staged_batch(batch_name, initial)`. The connection role needs schema access and privileges for staging, warehouse writes, audit writes, sequences, temporary tables, and the procedure. Successful batches are recorded in `audit.etl_run_log`. Retain the original CSVs and capture CLI errors in the orchestration task logs for failed batches.
