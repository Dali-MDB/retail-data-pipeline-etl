# Workshop 02: Data Preparation & Quality

## 1. Project overview

**Project:** Building a Reliable Data Pipeline: From Raw Data to Trusted, Governed, and Analysis-Ready Data  
**Component:** Member 1, KNIME Data Preparation & Quality

This component uses KNIME Analytics Platform to prepare, validate, transform and export the workshop datasets before their integration into PostgreSQL.

### Objectives
- Inspect the source datasets.
- Detect missing values, duplicates and invalid business values.
- Standardize selected text fields.
- Parse date and time fields.
- Validate relationships between fact and dimension tables.
- Classify sales records according to their quality status.
- Generate analysis-ready CSV outputs.
- Test the workflow against additional input batches.

## 2. Project architecture

`Raw CSV files → KNIME → PostgreSQL → SQL analytics → Dashboard`, orchestrated by Airflow

- **KNIME:** data ingestion, preparation, transformation and quality checks.
- **PostgreSQL:** structured storage, constraints and data loading.
- **Airflow:** order of the steps, retries, timeouts and history.
- **SQL analytics:** analytical queries and dashboard preparation.

## 3. Input datasets

| Dataset | Initial size | Purpose |
|---|---:|---|
| `dim_date` | 731 rows | Calendar dimension |
| `dim_product` | 400 rows | Product dimension |
| `dim_store` | 20 rows | Store dimension |
| `fact_sales` | 43,900 rows | Sales fact table |

## 4. Workflow execution

The workflow uses configurable input and output paths.

The four main CSV Reader nodes are parameterized through flow variables:
- `input_fact_sales`
- `input_dim_date`
- `input_dim_product`
- `input_dim_store`

Each path is converted from a string into a file-system path before being assigned to the CSV Reader's `source.path` parameter.

The five sales CSV Writers and three dimension CSV Writers also use configurable output paths.

The twelve paths of the workflow hold a placeholder, `__PROJECT_ROOT__`. `05_airflow/scripts/run_knime.py` writes the real paths for each batch in a private copy, and stops if one of the twelve nodes is missing or was renumbered.

To open the workflow in KNIME, export a copy with the paths of your machine, then import that copy:

```powershell
python 05_airflow/scripts/run_knime.py --batch day1 --export-workflow ..\retail_data_prep_day1.knwf
```

KNIME writes into a temporary folder. The files replace the previous ones only when KNIME has succeeded and each file has the expected header and rows. They come with `batch_manifest.json`, which holds the fingerprint of each file: `load_staging.py` refuses files that do not match it.

To run without the KNIME window, the script needs the NodePit Batch extension. It comes from [NodePit](https://nodepit.com/product/batch), not from KNIME. Close KNIME, then install it from PowerShell with the path of your own installation:

```powershell
& "$env:LOCALAPPDATA\Programs\KNIME\knimec.exe" -nosplash -consoleLog -application org.eclipse.equinox.p2.director -repository https://download.nodepit.com/5.12 -installIU com.nodepit.batch.feature.feature.group
```

The script runs from WSL2, as in the DAG, or directly from Windows with `python`. `KNIME_BIN` in `.env` then holds a Windows path.

Rejected rows go to `02_data/quarantine/<batch>/rejected_records.csv`. The script stops when the sales file of the batch is missing. When a batch has no dimension file, KNIME reads the Day 1 file as context and the script does not publish that output, so newer prices are never overwritten.

## 5. Generated outputs

### Dimension outputs
- `dim_date_processed.csv`
- `dim_product_processed.csv`
- `dim_store_processed.csv`

### Sales outputs
- `fact_sales_processed.csv`: complete processed sales dataset, including quality indicators.
- `fact_sales_pass.csv`: records classified as PASS.
- `fact_sales_review.csv`: records requiring review.
- `validated_records.csv`: records not classified as REJECT, including PASS and REVIEW.
- `rejected_records.csv`: records classified as REJECT.

The three sales quality statuses have distinct meanings:
- **PASS:** the record passed the implemented checks.
- **REVIEW:** the reported revenue differs from the computed one by more than 0.02. The record is kept and must be looked at.
- **REJECT:** the record violates an implemented business rule.

KNIME computes with floating-point numbers. For sale 1426 it found a difference of 0.020000000000038654 instead of 0.02, and 103 sales were wrongly classified as REVIEW. The workflow now rounds the computed amounts to 6 decimals, which gives 150 REVIEW sales for `day1`, as in exact arithmetic. This status stays **provisional**: PostgreSQL computes it again and has the last word.

## 6. Test datasets

Three testing batches were prepared:
- **Day 1:** original datasets.
- **Day 2:** additional valid sales, product update records and intentionally corrupted sales records.
- **Day 3:** a failure-test batch containing duplicate and invalid scenarios.

The corrupted Day 2 records are the separate batch `02_data/raw/day2_corrupted/`, so it can run like any other batch. The recorded results are in [testing_evidence_knime.md](../07_governance_and_evidence/testing_evidence_knime.md).

## 7. Scope and limitations

- The customer dimension is outside the scope of this KNIME component.
- KNIME rejects empty keys, empty measures and repeated `sale_id` values. It does not reject unknown product, store or date keys, because it sees only the files of the batch: in `day2`, 8 of the 20 valid sales use a product that is only in the warehouse. `staging.apply_sql_rules()` checks those keys after staging (see [knime_rules_mapping.md](knime_rules_mapping.md)).
- A key or measure that cannot be read as a number becomes empty in the outputs. The original text stays in `02_data/raw/<batch>/`.
- Only checks actually implemented and executed are reported as validated.

## 8. Deliverable

The exported workflow is `retail_data_prep.knwf`, in this folder.

See section 4 to open it in KNIME.
