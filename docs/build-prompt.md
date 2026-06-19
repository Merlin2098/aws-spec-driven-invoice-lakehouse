# Build Prompt — Invoice Lakehouse

> Use this prompt to instruct an AI agent to build the Invoice Lakehouse lab
> from scratch, starting only from the specs in this repository.

---

## Prompt

```
You are an AI agent working inside the Invoice Lakehouse repository.
Before doing anything, read AGENTS.md — all rules, approval boundaries, and
skill discovery instructions there apply to every task below.

Your goal is to build and verify a working Medallion pipeline on AWS from the
specs in this repository. Work through the phases below in order. Do not
proceed to the next phase until the current one is complete and verified.

---

## Phase 0 — Orient

1. Read AGENTS.md.
2. Read specs/ANALYSIS.md to understand the current system state.
3. Read the following specs in order:
   - specs/business/business-spec.md
   - specs/platform/cloud-spec.md
   - specs/platform/infrastructure-spec.md
   - specs/data/processing-spec.md
   - specs/data/validation-spec.md
   - specs/data/data-product-spec.md
   - specs/framework/framework-spec.md
   - specs/generation/generation-spec.md
4. Read ai/skills.yaml to discover the relevant skills for this project.
5. Search the repository for existing implementations before creating any file.
   Prefer modifying or extending existing files over creating new ones.

---

## Phase 1 — Generate synthetic data

Run:

  python src/data_gen/generate_invoices.py --size 100 --seed 42

This produces data/input/invoices.csv (gitignored). Verify the file exists
before continuing.

---

## Phase 2 — Deploy base infrastructure

From infra/:

  terraform init
  terraform apply -var="image_tag=latest"

Expected resources created: S3 (×2), ECR (×1), IAM role + policies, Lambda (×3),
SQS DLQ (×3), Glue DB + 4 external tables, Athena workgroup, CloudWatch log
groups (×3) + metric alarms (×3), AWS Budget + SNS topic.

STOP — do not run terraform apply without user approval (AGENTS.md boundary).
Present the plan output and wait for explicit confirmation before applying.

After apply, the Lambda functions will show an image error — this is expected
because the ECR image does not exist yet. Continue to Phase 3.

---

## Phase 3 — Build and publish the container image

Run:

  make docker-push

This executes scripts/docker_push.sh, which:
- Builds the image with --platform linux/amd64 --provenance=false
  (--provenance=false is mandatory — without it Lambda rejects the OCI manifest)
- Tags with both `latest` and the current git short SHA
- Pushes both tags to ECR

Prerequisite: Docker Desktop must be running with linux/amd64 support.

---

## Phase 4 — Re-apply Terraform with the real image tag

  IMAGE_TAG=$(git rev-parse --short HEAD)
  cd infra
  terraform apply -var="image_tag=$IMAGE_TAG"

STOP — present the plan and wait for user approval before applying.

After this apply all three Lambda functions are updated and the pipeline is live.

---

## Phase 5 — Run the E2E test

  python tests/aws/smoke/e2e_medallion.py

The test:
1. Uploads data/input/invoices.csv to landing/incoming/ in the data bucket.
2. Waits 90 seconds for the Medallion chain to complete (validator →
   bronze-to-silver → silver-to-gold).
3. Verifies objects exist in Bronze, Silver, Gold, and Rejected prefixes.
4. Discovers the actual partition_ts from the Bronze S3 key
   (bronze/invoices/partition_ts=YYYYMMDDHHMMSS/...) — this value is set by
   the Lambda at runtime and cannot be predicted in advance.
5. Runs Athena queries against Bronze and Gold using that static partition_ts
   (queries without WHERE partition_ts = '...' will fail with
   CONSTRAINT_VIOLATION due to partition projection type = injected).
6. Downloads CloudWatch logs for all three Lambdas and scans for errors.
7. Saves all artefacts to logs/e2e/run_<YYYYMMDDHHMMSS>/.

Expected final output: [RESULT] PASS

If Lambdas are slow (cold start or distant region), increase the wait:
  python tests/aws/smoke/e2e_medallion.py --wait-seconds 120 --athena-poll-seconds 120

---

## Phase 6 — Destroy the environment

  cd infra
  terraform destroy

STOP — do not run terraform destroy without explicit user approval.

The destroy succeeds without manual intervention because:
- force_destroy = true on both S3 buckets
- force_delete = true on the ECR repository
- force_destroy = true on the Athena workgroup

---

## Constraints and rules that apply throughout

### AGENTS.md hard boundaries
- Never run terraform apply or terraform destroy without explicit user approval.
- Never modify terraform.tfstate.
- Never create resources without the mandatory tags: Project, Environment, ManagedBy.
- Never omit retention_in_days on any CloudWatch log group.
- Never enable S3 versioning unless explicitly requested.

### Infrastructure pitfalls (from specs/platform/infrastructure-spec.md)
- Lambda uses ECR image deployment (not ZIP). Do not add source_code_hash,
  filename, or s3_key to image-based Lambda functions — the provider will error.
- Use --provenance=false in every docker build command.
- Athena partition projection type = injected requires a static WHERE clause on
  partition_ts in every query.
- AWS Budgets notification blocks require at least one subscriber — use
  dynamic "notification" with for_each = var.budget_alert_email != "" ? [1] : [].
- Athena workgroup must have force_destroy = true.
- The sqs:SendMessage inline policy for each DLQ must be declared in the lambda
  module (not iam), where the DLQ ARN is known. Placing it in iam creates a
  circular dependency.
- All three Lambda triggers must be in one aws_s3_bucket_notification resource.
  Bronze and Silver triggers must include filter_suffix = ".parquet".

### Python environment
- Use Python 3.12 or 3.13. Do not use Python 3.14 (SSL regression with boto3).
- Use uv for all Python dependency management (see pyproject.toml and uv.lock).

### Code and file creation
- Search for existing implementations before creating any file.
- Prefer modifying or extending existing files over creating new ones.
- Do not duplicate Terraform modules, ETL jobs, SQL transformations, or config.
- Follow the modular structure defined in specs/framework/framework-spec.md:
  infra/ modules: s3, ecr, iam, lambda, glue, athena, monitoring
  src/jobs/: validator.py, bronze_to_silver.py, silver_to_gold.py
  tests/: unit tests (pytest) + tests/aws/smoke/ (E2E Python + PowerShell)

### Skill usage (AGENTS.md)
Discover relevant skills automatically from ai/skills/ without explicit invocation:
- Lambda + ECR: ai/skills/aws/lambda_functions.md
- Terraform style: ai/skills/terraform/terraform_style.md, modules.md
- IAM: ai/skills/aws/iam_policies.md, ai/skills/terraform/iam_least_privilege.md
- Athena: ai/skills/data/athena_patterns.md
- Glue: ai/skills/aws/glue_jobs.md
- Testing: ai/skills/python/python_testing_quality.md, ai/skills/aws/aws_smoke_testing.md
- Logging: ai/skills/aws/cloudwatch_logging.md
- Budgets/governance: ai/skills/terraform/terraform_governance.md

---

## Success criteria (from specs/business/business-spec.md)

- Valid invoices stored in Bronze, Silver, and Gold Parquet layers.
- Invalid invoices isolated in Rejected CSV layer.
- Athena SQL queries return results against Bronze and Gold.
- Full infrastructure can be deployed and destroyed on demand with no manual steps.
- E2E test reports [RESULT] PASS.
```
