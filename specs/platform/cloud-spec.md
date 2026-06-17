# Cloud Specification

> **Scope:** AWS platform-level decisions — region, account model, services, and
> service-level constraints. For IaC tooling, backend, and tagging see
> [`infrastructure-spec.md`](infrastructure-spec.md).

## Cloud Provider

Amazon Web Services (AWS)

## Region

`us-east-1` (N. Virginia) — default for all resources.

Overridable via Terraform variable `aws_region`.

## Account Model

Single AWS account. Environment isolation is achieved via resource naming
(`{project}-{environment}-*`) and mandatory tags, not separate accounts.

## Services Used

| Service | Role in the pipeline |
| ------- | -------------------- |
| Amazon S3 | Storage for all data layers (Landing, Bronze, Silver, Rejected, Athena results) and Lambda artifact |
| AWS Lambda | Event-driven processing engine triggered by S3 ObjectCreated events |
| AWS Glue Data Catalog | Metadata catalog (databases + external tables) enabling Athena SQL access |
| Amazon Athena | Serverless SQL query engine for analytical access to Bronze and Silver layers |
| Amazon CloudWatch Logs | Structured logging for Lambda execution |
| Amazon SNS | Budget alert notifications |
| AWS Budgets | Monthly cost guardrail with 80% actual and 100% forecasted alerts |
| AWS IAM | Least-privilege roles and policies for Lambda execution |

## Service Constraints and Limits

### Lambda

- Maximum timeout: 15 minutes. Configure pipeline Lambda at **≤ 5 minutes** to
  ensure cost control and avoid silent hangs.
- Runtime: Python 3.12 (or latest supported at deploy time).
- Memory: 256 MB default; adjust based on file size benchmarks.
- Deployment: packaged as a ZIP artifact uploaded to the artifact S3 bucket.

### S3

- Versioning: **disabled by default** across all data-layer buckets. Versioning
  prevents clean `terraform destroy` in ephemeral environments and increases cost.
  Enable only when explicitly justified and approved (see
  [`infrastructure-spec.md`](infrastructure-spec.md)).
- Encryption: SSE-AES256 on all buckets.
- Public access: blocked on all buckets.

### Athena

- Charges **per byte scanned**. All queries must include the `partition_date`
  filter to activate partition pruning and avoid full-table scans.
- A **named workgroup** with `bytes_scanned_cutoff_per_query` must be declared
  in Terraform — no default limit exists at the service level.
- A **query result location** (S3 bucket / prefix) is required. Athena cannot
  execute queries without one.
- Queries are **asynchronous**: `start_query_execution` returns an execution ID;
  results must be polled via `get_query_execution`.

### AWS Glue Data Catalog

- Athena uses Glue as its metadata catalog. Each data layer that exposes SQL
  access requires an `aws_glue_catalog_database` and one or more
  `aws_glue_catalog_table` resources declared as `EXTERNAL_TABLE`.
- Use **partition projection** for the `partition_date` column to avoid
  `MSCK REPAIR TABLE` and reduce metadata scan cost.

## Cost Policy

- Environment is **ephemeral**: all resources must be removable after the
  demonstration via a single `terraform destroy`.
- Monthly budget: USD 25 (configurable via `budget_limit_usd` variable).
- Alert thresholds: 80% actual spend; 100% forecasted spend.
- No long-running or always-on compute services (no EC2, no ECS, no Glue ETL jobs
  with persistent dev endpoints).
