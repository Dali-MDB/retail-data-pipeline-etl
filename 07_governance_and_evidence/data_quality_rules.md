# Data quality rules

PostgreSQL validates the structured data it receives from KNIME and preserves KNIME's classification for investigation.

| Quality dimension | PostgreSQL check or evidence |
|---|---|
| Accuracy | The validation query compares reported and calculated revenue, with a tolerance for floating-point differences. Differences outside the business threshold remain REVIEW. This checks internal arithmetic and does not independently verify the source transaction. |
| Completeness | The initial batch must contain 731 dates, 400 products, 20 stores and 43,900 accepted sales. Required fields use `NOT NULL`, while dates without a holiday may have a null holiday name. |
| Consistency | Date, product and store keys must resolve. New sales must agree with their product category. Revenue and quality statuses must agree with the source checks and threshold. |
| Validity | Typed columns and the shared positive-amount domain enforce valid dates, positive amounts, integer quantities and the allowed discount range. The loader validates the KNIME CSV header before copying rows. |
| Uniqueness | Warehouse primary keys enforce uniqueness. The batch procedure rejects duplicate sale IDs within a batch and changed payloads for existing IDs. An exact retry is safe. |
| Timeliness | Batch audit timestamps record when a successful load was logged. The warehouse has no configured freshness SLA or source-arrival alert. |

PASS and REVIEW are loaded into the warehouse. REJECT rows are stored with their original fields and a rejection reason in `audit.rejected_records`. A database error affecting accepted rows rolls back the entire load. Successful and failed CLI attempts and product changes are available to authorized auditing accounts.

Details and measured results are recorded in the [PostgreSQL validation evidence](postgresql_validation.md).
