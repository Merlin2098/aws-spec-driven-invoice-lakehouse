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
| Amazon S3 | Storage for all Medallion layers (Landing, Bronze, Silver, Gold, Rejected) and Athena results |
| AWS Lambda | 3 event-driven functions chained by S3 ObjectCreated triggers (validator, bronze-to-silver, silver-to-gold) |
| Amazon ECR | Single container registry for all 3 Lambda functions (one image, 3 handler overrides) |
| Amazon SQS | Dead Letter Queue per Lambda function for failed invocation capture |
| AWS Glue Data Catalog | Metadata catalog: 1 database + 4 external tables (landing CSV + bronze/silver/gold Parquet) |
| Amazon Athena | Serverless SQL query engine for analytical access to all 4 Medallion layers; E2E test queries Bronze + Gold |
| Amazon CloudWatch Logs | Structured JSON logging: 1 log group + 1 error alarm per Lambda function |
| Amazon SNS | Budget alert notifications |
| AWS Budgets | Monthly cost guardrail with 80% actual and 100% forecasted alerts |
| AWS IAM | Single shared Lambda execution role with least-privilege S3, CloudWatch wildcard, and ECR pull |

## Service Constraints and Limits

### Lambda

- Maximum timeout: 15 minutes. Configure pipeline Lambdas at **≤ 5 minutes** to
  ensure cost control and avoid silent hangs.
- Runtime: Python 3.12 (or latest supported at deploy time).
- Memory: 256 MB default; adjust based on file size benchmarks.
- Deployment: **container image** stored in Amazon ECR. The ZIP deployment model
  is not used because `pyarrow` alone is ~154 MB uncompressed, which causes the
  uncompressed ZIP to exceed the 250 MB hard Lambda limit once all runtime
  dependencies are included. Container images have a 10 GB limit and avoid this
  constraint entirely.

#### Multi-handler single-image pattern

All three Lambda functions share **one ECR image**. Each `aws_lambda_function` resource
overrides the container entry point via:

```hcl
image_config {
  command = ["src.jobs.<module>.handler"]
}
```

Terraform uses `for_each` over a `locals` map to declare all three functions, DLQs,
permissions, and log groups from a single block. The image bundles all handler modules;
Terraform selects the active one per function at deploy time.

### ECR

- **One private repository** for all pipeline Lambda functions:
  `{project}-{environment}-invoice-handler`. Handlers are distinguished by
  `image_config.command`, not by separate repositories.
- Image tag strategy: use the Git commit SHA as the image tag for traceability;
  also tag `latest` for the most recent build.
- Lifecycle policy: retain the last 5 images; delete untagged images after 1 day.
  This prevents unbounded storage cost in ephemeral environments.
- `force_delete = true` on the ECR repository so `terraform destroy` succeeds
  even when images are present (consistent with the ephemeral environment policy).

### S3

- Versioning: **disabled by default** across all data-layer buckets. Versioning
  prevents clean `terraform destroy` in ephemeral environments and increases cost.
  Enable only when explicitly justified and approved (see
  [`infrastructure-spec.md`](infrastructure-spec.md)).
- Encryption: SSE-AES256 on all buckets.
- Public access: blocked on all buckets.

### Athena

- Charges **per byte scanned**. All queries must include the `partition_ts`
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
- Use **partition projection** with `type = "injected"` for the `partition_ts`
  column (format `YYYYMMDDHHmmss`, one partition per pipeline run) to avoid
  `MSCK REPAIR TABLE` and reduce metadata scan cost.

## Cost Policy

- Environment is **ephemeral**: all resources must be removable after the
  demonstration via a single `terraform destroy`.
- Monthly budget: USD 25 (configurable via `budget_limit_usd` variable).
- Alert thresholds: 80% actual spend; 100% forecasted spend.
- No long-running or always-on compute services (no EC2, no ECS, no Glue ETL jobs
  with persistent dev endpoints).
