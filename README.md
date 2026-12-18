# Retail Data Pipeline ETL

The PostgreSQL component builds the retail star schema and loads the KNIME sales and dimension exports. Start with the [database runbook](04_database/README.md) to create the database, run the sample batches, and verify transaction rollback, and see the [Airflow orchestration runbook](05_airflow/README.md) for running the `retail_etl_pipeline` DAG in WSL2 (`Ubuntu-24.04`). The [PostgreSQL validation results](07_governance_and_evidence/postgresql_validation.md) record the tested counts and failure cases.
