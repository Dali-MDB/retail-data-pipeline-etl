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

`Raw CSV files → KNIME → PostgreSQL → Airflow → SQL analytics / Dashboard`

- **KNIME:** data ingestion, preparation, transformation and quality checks.
- **PostgreSQL:** structured storage, constraints and data loading.
- **Airflow:** workflow orchestration and scheduling.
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

**Important:** the default paths were configured for the original Windows workspace. When moving the project to another computer, update the path configuration variables before executing the workflow.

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
- **REVIEW:** the record requires investigation but is not automatically rejected.
- **REJECT:** the record violates an implemented business rule.

Records classified as REVIEW are preserved. They are not automatically deleted or treated as rejected.

## 6. Test datasets

Three testing batches were prepared:
- **Day 1:** original datasets.
- **Day 2:** additional valid sales, product update records and intentionally corrupted sales records.
- **Day 3:** a failure-test batch containing duplicate and invalid scenarios.

The recorded test results are documented in `TESTING_EVIDENCE.md`.

## 7. Scope and limitations

- The customer dimension is outside the scope of this KNIME component.
- The Day 2 product update file is a separate input batch; its presence does not imply that the updates were loaded into the dimension workflow.
- The Day 3 failure-test batch was prepared, but its execution results are not included in the currently confirmed evidence.
- Only checks actually implemented and executed are reported as validated.

## 8. Deliverable

The exported workflow should be placed in this documentation folder as:

`Workshop02_Data_Preparation_Quality.knwf`

It can be imported into another KNIME Analytics Platform environment. After import, review the configured paths before execution.
