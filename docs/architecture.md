# Invoice Lakehouse - Architecture

## Overview

Event-driven pipeline that validates and classifies uploaded invoice CSV files through
a full **Medallion architecture** (Landing -> Bronze -> Silver -> Gold) for analytical
querying via SQL. Invalid rows exit the chain laterally to a Rejected layer.

```
landing/incoming/*.csv
        |
        |  s3:ObjectCreated
        v
 invoice-validator  (ECR image: src.jobs.validator.handler)
        |
        +-- valid rows -----> bronze/invoices/partition_date=YYYY-MM-DD/*.parquet
        |                              |
        |                              |  s3:ObjectCreated (.parquet suffix)
        |                              v
        |                    invoice-bronze-to-silver  (src.jobs.bronze_to_silver.handler)
        |                              |
        |                              +-- amount_eur, invoice_month, customer_id.upper()
        |                              |
        |                              v
        |                    silver/invoices/partition_date=YYYY-MM-DD/*.parquet
        |                              |
        |                              |  s3:ObjectCreated (.parquet suffix)
        |                              v
        |                    invoice-silver-to-gold  (src.jobs.silver_to_gold.handler)
        |                              |
        |                              v
        |                    gold/invoices_summary/partition_date=YYYY-MM-DD/*.parquet
        |
        +-- invalid rows ---> rejected/invoices/*.csv  (+ rejection_reason column)
                                    ^
                              ETag marker: bronze/invoices/_processed/{etag}.marker

Glue Data Catalog (invoices_db)
   +-- landing_invoices     <- EXTERNAL CSV table  -> landing/incoming/
   +-- bronze_invoices      <- EXTERNAL Parquet    -> bronze/invoices/     (partition projection)
   +-- silver_invoices      <- EXTERNAL Parquet    -> silver/invoices/     (partition projection)
   +-- gold_invoices_summary <- EXTERNAL Parquet   -> gold/invoices_summary/ (partition projection)

Amazon Athena (workgroup: data-platform-dev-invoices)
   +-- SQL queries against all 4 Glue tables
       (include WHERE partition_date = '...' to activate partition pruning)
```

## Data Layers

All layers reside in a **single S3 data bucket** (`{project}-{env}-data-{account_id}`)
separated by prefix. A separate bucket holds Athena query results.

| Layer    | Format  | S3 Prefix                                         | Purpose |
|----------|---------|---------------------------------------------------|---------|
| Landing  | CSV     | `landing/incoming/`                               | Raw uploaded files, queryable as-is |
| Bronze   | Parquet | `bronze/invoices/partition_date=YYYY-MM-DD/`      | Validated, type-coerced, schema-enforced |
| Silver   | Parquet | `silver/invoices/partition_date=YYYY-MM-DD/`      | Enriched: `amount_eur`, `invoice_month`, `customer_id` normalized |
| Gold     | Parquet | `gold/invoices_summary/partition_date=YYYY-MM-DD/`| Aggregated KPIs per `(customer_id, invoice_month)` |
| Rejected | CSV     | `rejected/invoices/`                              | Rows that failed validation, for human review |

## Lambda Functions

Three Lambda functions share a **single ECR container image**. Each function overrides
the container entry point via `image_config { command = [...] }` in Terraform.

| Function | Handler module | Trigger prefix | Trigger suffix |
|---|---|---|---|
| `invoice-validator` | `src.jobs.validator` | `landing/incoming/` | - |
| `invoice-bronze-to-silver` | `src.jobs.bronze_to_silver` | `bronze/invoices/` | `.parquet` |
| `invoice-silver-to-gold` | `src.jobs.silver_to_gold` | `silver/invoices/` | `.parquet` |

Each function has a dedicated SQS Dead Letter Queue and CloudWatch log group.
All three share a single IAM execution role (`lambda-execution-role`).

## Infrastructure Modules

| Module              | Resources |
|---------------------|-----------|
| `infra/s3/`         | 2 S3 buckets: `data` (all Medallion layers) + `athena-results` |
| `infra/ecr/`        | 1 ECR private repository; lifecycle policy retains last 5 images |
| `infra/iam/`        | Shared Lambda execution role: least-privilege S3 + CloudWatch wildcard (`invoice-*`) + ECR pull |
| `infra/monitoring/` | 3 CloudWatch log groups + 3 error alarms (one per Lambda function) |
| `infra/lambda/`     | 3 Lambda functions (`for_each`), 3 SQS DLQs, 3 `aws_lambda_permission`, 1 `aws_s3_bucket_notification` with all 3 trigger blocks |
| `infra/glue/`       | Glue catalog database + 4 external tables with partition projection (landing CSV + bronze/silver/gold Parquet) |
| `infra/athena/`     | Athena workgroup with output location and `bytes_scanned_cutoff_per_query = 1 GB` |

Root `infra/main.tf` also manages: AWS Budget + SNS cost alerts.

## Repository Layout (key paths)

```
docker/
  Dockerfile                  # Lambda container image (python:3.12 base)
src/
  jobs/
    validator.py              # invoice-validator handler
    bronze_to_silver.py       # invoice-bronze-to-silver handler
    silver_to_gold.py         # invoice-silver-to-gold handler
    invoice_handler.py        # backward-compat shim -> validator.py
  contracts/
    invoices_contract.json    # JSON Schema contract for validation
  config/
    invoice_job_config.yaml   # job-level configuration
  requirements-lambda.txt     # runtime deps: boto3, pyarrow, jsonschema
scripts/
  docker_push.sh              # build + push ECR image (invoked by make docker-push)
tests/
  test_handler.py             # unit tests: validator via invoice_handler shim
  test_bronze_to_silver.py    # unit tests: bronze-to-silver enrichment
  test_silver_to_gold.py      # unit tests: silver-to-gold aggregation
  test_validation.py          # unit tests: contract validation rules
  test_data_gen.py            # unit tests: data generation
  aws/
    smoke/
      e2e_medallion.ps1       # E2E test: full chain + Athena + CloudWatch log download
    precheck/                 # IAM, tags, budget, resource existence checks
    logs/                     # utilities: download CW logs, export TF outputs
```

## ADR-001: Full Medallion architecture with Gold layer

**Decision:** This pipeline implements Landing / Bronze / Silver / Gold / Rejected.

**Rationale:** A dedicated Gold layer provides pre-aggregated KPIs
(`invoice_count`, `total_amount`, `total_amount_eur` per `customer_id` + `invoice_month`)
queryable directly from Athena without per-query aggregation. This demonstrates the
full Medallion pattern and reduces query cost for BI consumers.

## ADR-002: One ECR image, three Lambda handlers

**Decision:** All three Lambda functions share a single ECR repository. Each function
overrides the container `CMD` via `image_config { command = ["src.jobs.<module>.handler"] }`
in Terraform.

**Rationale:** Maintaining three separate images would triple ECR storage, build time,
and push steps with no functional benefit. A single image with per-function handler
override is the AWS-recommended pattern for multi-handler container Lambdas and keeps
the CI/CD pipeline (`make docker-push`) unchanged regardless of how many functions exist.

## ADR-003: S3 notification singleton with suffix filters for loop prevention

**Decision:** All three S3 triggers are declared in a single `aws_s3_bucket_notification`
resource. Bronze and Silver triggers apply `filter_suffix = ".parquet"`.

**Rationale:** Terraform only allows one `aws_s3_bucket_notification` per bucket.
The `.parquet` suffix filter ensures ETag markers (`.marker`) and Rejected CSVs never
trigger downstream Lambdas. A secondary Python guard inside each handler (prefix + suffix
check) provides defence-in-depth against misconfigured infrastructure.

## ADR-004: Athena workgroup with bytes_scanned_cutoff_per_query

**Decision:** Athena workgroup enforces `bytes_scanned_cutoff_per_query = 1 GB` for dev.

**Rationale:** Athena charges per byte scanned. Without a cutoff, a query missing a
`partition_date` filter scans the entire layer and generates unexpected costs. The cutoff
acts as a hard cost guardrail in ephemeral demo environments.

## ADR-005: Partition projection instead of MSCK REPAIR TABLE

**Decision:** All Glue catalog tables (Bronze, Silver, Gold) use partition projection
on `partition_date`.

**Rationale:** `MSCK REPAIR TABLE` requires an explicit call after every new partition
and scales poorly. Partition projection resolves partition paths directly from S3 key
patterns, eliminating the repair step and reducing Glue metadata costs.

## ADR-006: Lambda deployed as ECR container image, not ZIP

**Decision:** Lambda functions are deployed as Docker container images stored in ECR.

**Rationale:** `pyarrow` alone is ~154 MB uncompressed. Combined with `boto3`/`botocore`
(~21 MB) the total exceeds the 250 MB hard Lambda ZIP limit
(`InvalidParameterValueException: Unzipped size must be smaller than 262144000 bytes`).
Container images support up to 10 GB and remove this constraint without requiring
changes to handler code or the processing model.

## ADR-007: Dockerfile located in docker/ subdirectory

**Decision:** `Dockerfile` lives at `docker/Dockerfile`, not the repo root.

**Rationale:** Keeps the repo root clean and separates build artifacts from project
configuration. The build context remains the repo root (`.`) so all `COPY src/` paths
resolve correctly. `scripts/docker_push.sh` passes `-f docker/Dockerfile` explicitly.

## Deployment

```bash
# 1. Initialize Terraform (first time only)
cd infra && terraform init

# 2. Apply infrastructure (creates ECR + all other resources)
#    Requires explicit approval -- see AGENTS.md Approval Boundaries.
terraform apply -var="image_tag=latest"

# 3. Build and push the Lambda container image (from repo root)
cd ..
make docker-push

# 4. Re-apply to update Lambda functions with the new image tag
cd infra
terraform apply -var="image_tag=<sha>"

# 5. Teardown
terraform destroy
```

> **Note:** `--provenance=false` is set automatically by `scripts/docker_push.sh`.
> Docker Desktop on Windows generates an OCI manifest list by default, which Lambda
> rejects. The flag forces a single-platform Docker schema v2 manifest.

## Validation

```bash
# Unit tests (no AWS required) -- 52 tests
make test

# AWS resource precheck (after terraform apply)
.\tests\aws\precheck\smoke_resources.ps1
.\tests\aws\precheck\validate_iam.ps1

# Full E2E Medallion test: upload CSV, verify all 4 layers in S3 + Athena,
# download CloudWatch logs from all 3 Lambdas into logs/e2e/run_<timestamp>/
.\tests\aws\smoke\e2e_medallion.ps1

# Optional: extend timeouts for slower environments
.\tests\aws\smoke\e2e_medallion.ps1 -WaitSeconds 120 -AthenaPollSeconds 120
```

### E2E test artifacts

Each run of `e2e_medallion.ps1` produces a timestamped folder:

```
logs/e2e/run_<YYYYMMDDHHMMSS>/
  e2e_medallion.log               -- PASS/FAIL summary for every check
  cloudwatch_validator.log        -- CloudWatch events from invoice-validator
  cloudwatch_bronze_to_silver.log -- CloudWatch events from invoice-bronze-to-silver
  cloudwatch_silver_to_gold.log   -- CloudWatch events from invoice-silver-to-gold
  athena_landing.csv              -- Athena result: landing_invoices
  athena_bronze.csv               -- Athena result: bronze_invoices
  athena_silver.csv               -- Athena result: silver_invoices
  athena_gold.csv                 -- Athena result: gold_invoices_summary
```
