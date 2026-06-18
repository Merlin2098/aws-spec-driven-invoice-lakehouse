# Infrastructure Specification

## Infrastructure as Code Tool

Terraform

## Terraform Backend

Local Backend

## Deployment Requirements

- Terraform Validate
- Terraform Plan
- Terraform Apply

## Destruction Requirements

- Terraform Destroy
- Force destroy enabled for buckets

## Tagging Requirements

Every resource must include:

- Project
- Environment
- ManagedBy

## Cost Control Requirements

The environment is considered ephemeral.

All resources must be removable after the demonstration.

---

## Known Terraform Pitfalls

These patterns have caused `terraform apply` failures in this project and must
be followed in any future recreation of the lab.

### Lambda `source_code_hash` — use `filebase64sha256`, not S3 ETag

**Problem:** passing `aws_s3_object.artifact_bundle.etag` as `source_code_hash`
causes a provider inconsistency error when the ZIP is large enough that S3
uploads it as a multipart upload:

```
Provider produced inconsistent final plan
.source_code_hash: was "1b46ae6f..." but now "1b95f76a...-21"
```

The multipart ETag (`<md5>-<parts>`) format is not a plain MD5 and cannot be
compared with the local `filemd5()` value the provider computed during plan.

**Rule:** always compute `source_code_hash` from the local file using
`filebase64sha256(var.artifact_path)`. Pass it as a dedicated variable to the
lambda module — do **not** reuse `artifact_etag`.

```hcl
# root main.tf
module "lambda" {
  artifact_source_code_hash = filebase64sha256(var.artifact_path)
  ...
}

# lambda/main.tf
resource "aws_lambda_function" "..." {
  source_code_hash = var.artifact_source_code_hash
}
```

Additionally, set `lifecycle { ignore_changes = [etag] }` on the
`aws_s3_object` resource so Terraform does not attempt to diff the ETag after
the initial upload.

---

### Lambda deployment model — ECR image, not ZIP

**Why ECR:** `pyarrow` alone is ~154 MB uncompressed. With `boto3`/`botocore`
(~21 MB) the total exceeds the **250 MB hard limit** for Lambda uncompressed ZIPs
(`InvalidParameterValueException: Unzipped size must be smaller than 262144000
bytes`). Container images have a 10 GB limit and avoid this constraint.

**Terraform resources required:**

```hcl
# infra/ecr/main.tf
resource "aws_ecr_repository" "lambda_image" {
  name         = "${var.project}-${var.environment}-invoice-handler"
  force_delete = true   # required for terraform destroy in ephemeral envs
  ...
}

resource "aws_ecr_lifecycle_policy" "lambda_image" {
  repository = aws_ecr_repository.lambda_image.name
  policy     = jsonencode({ rules = [
    { rulePriority = 1, description = "Keep last 5 images",
      selection = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 5 },
      action = { type = "expire" } }
  ]})
}
```

**Lambda function declaration — multi-handler `for_each` pattern:**

All three Medallion Lambda functions share one ECR image. Use `for_each` over a
`locals` map so each function gets its own name, handler command, DLQ, log group,
and S3 permission without duplicating `aws_lambda_function` blocks:

```hcl
# infra/lambda/main.tf
locals {
  functions = {
    validator = {
      name      = "${var.name_prefix}-invoice-validator"
      command   = ["src.jobs.validator.handler"]
      log_group = var.log_group_name_validator
    }
    bronze_to_silver = {
      name      = "${var.name_prefix}-invoice-bronze-to-silver"
      command   = ["src.jobs.bronze_to_silver.handler"]
      log_group = var.log_group_name_bronze_to_silver
    }
    silver_to_gold = {
      name      = "${var.name_prefix}-invoice-silver-to-gold"
      command   = ["src.jobs.silver_to_gold.handler"]
      log_group = var.log_group_name_silver_to_gold
    }
  }
}

resource "aws_lambda_function" "pipeline" {
  for_each      = local.functions
  function_name = each.value.name
  package_type  = "Image"
  image_uri     = "${var.ecr_repository_url}:${var.image_tag}"
  role          = var.execution_role_arn

  image_config {
    command = each.value.command
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.dlq[each.key].arn
  }

  logging_config {
    log_format = "JSON"
    log_group  = each.value.log_group
  }
  # No filename, s3_key, s3_object_version, or source_code_hash when using Image
}
```

**S3 triggers — singleton notification resource:**

Terraform only allows one `aws_s3_bucket_notification` per bucket. All three
triggers must be declared in the same resource. Bronze and Silver triggers must
include `filter_suffix = ".parquet"` to prevent loop re-invocation:

```hcl
resource "aws_s3_bucket_notification" "data_triggers" {
  bucket = var.data_bucket_name

  lambda_function {
    lambda_function_arn = aws_lambda_function.pipeline["validator"].arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "landing/incoming/"
  }

  lambda_function {
    lambda_function_arn = aws_lambda_function.pipeline["bronze_to_silver"].arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "bronze/invoices/"
    filter_suffix       = ".parquet"
  }

  lambda_function {
    lambda_function_arn = aws_lambda_function.pipeline["silver_to_gold"].arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "silver/invoices/"
    filter_suffix       = ".parquet"
  }

  depends_on = [
    aws_lambda_permission.allow_s3["validator"],
    aws_lambda_permission.allow_s3["bronze_to_silver"],
    aws_lambda_permission.allow_s3["silver_to_gold"],
  ]
}
```

**Build and push workflow (`make docker-push` → `scripts/docker_push.sh`):**

```bash
IMAGE_TAG=$(git rev-parse --short HEAD)
REPO_URL=$(terraform -chdir=infra output -raw ecr_repository_url)

docker build \
  --platform linux/amd64 \
  --provenance=false \
  -f docker/Dockerfile \       # Dockerfile lives in docker/, context is repo root
  -t "$REPO_URL:$IMAGE_TAG" \
  -t "$REPO_URL:latest" \
  .
aws ecr get-login-password --region us-east-1 | \
  docker login --username AWS --password-stdin "$REPO_URL"
docker push "$REPO_URL:$IMAGE_TAG"
docker push "$REPO_URL:latest"
```

> **`--provenance=false` is mandatory.** Docker Desktop on Windows (and any
> BuildKit version >= 0.11) generates an OCI manifest list with an embedded
> attestation manifest by default. Lambda rejects this format:
>
> ```
> InvalidParameterValueException: The image manifest, config or layer media
> type for the source image ... is not supported.
> ```
>
> `--provenance=false` produces a single-platform Docker schema v2 manifest,
> which is the only format Lambda accepts. Omitting this flag causes the apply
> to fail even though the push to ECR succeeds.

**`docker/Dockerfile` pattern for Python Lambda:**

The Dockerfile lives at `docker/Dockerfile`. The build context is always the repo
root (`.`) so `COPY src/` paths resolve correctly. Pass `-f docker/Dockerfile` to
`docker build` explicitly.

```dockerfile
FROM public.ecr.aws/lambda/python:3.12
COPY src/requirements-lambda.txt .
RUN pip install -r requirements-lambda.txt --no-cache-dir
COPY src/ ${LAMBDA_TASK_ROOT}/src/
CMD ["src.jobs.invoice_handler.handler"]
```

The `CMD` in the Dockerfile is the fallback default. Each Lambda function overrides
it via `image_config { command = [...] }` in Terraform.

**Rules:**
- Always set `force_delete = true` on ECR repositories — `terraform destroy` fails
  if images remain.
- Pass the image tag as a Terraform variable (`image_tag`); do not hardcode `latest`
  in the function resource (it prevents Terraform from detecting code updates).
- The `source_code_hash` / `s3_key` / `filename` arguments must be **absent** on
  image-based Lambda functions — including them causes a provider error.
- Build with `-f docker/Dockerfile` and `.` as context — never change the build context
  to `docker/` or the `COPY src/` paths will fail.

---

### Athena result download — S3 propagation lag after `SUCCEEDED`

**Problem:** Athena transitions a query to `SUCCEEDED` before the result CSV is
written and visible in S3. A single `aws s3 cp` immediately after polling
completes returns HTTP 404:

```
fatal error: An error occurred (404) when calling the HeadObject operation:
Key "e2e-results/<run>/<queryId>.csv" does not exist
```

This produces a false `[FAIL]` in any test or script that downloads the result
right after the status check.

**Rule:** retry the `aws s3 cp` up to 6 times with a 5-second delay between
attempts (30s total). Only declare failure if all retries are exhausted.

```powershell
$maxTry = 6
for ($i = 1; $i -le $maxTry; $i++) {
    $out = aws s3 cp $s3Uri $OutputFile 2>&1
    if ($LASTEXITCODE -eq 0) { return $true }
    if ($i -lt $maxTry) { Start-Sleep -Seconds 5 }
}
return $false
```

---

### AWS Budgets — `notification` blocks require at least one subscriber

**Problem:** when `budget_alert_email` is empty, passing
`subscriber_email_addresses = []` inside a `notification` block causes:

```
Budget notification must have at least one subscriber
```

AWS does not accept a notification with an empty subscriber list, even though
the HCL is syntactically valid.

**Rule:** wrap every `notification` block inside a `dynamic "notification"`
with `for_each = var.budget_alert_email != "" ? [1] : []`. This omits the
block entirely when no email is configured.

```hcl
dynamic "notification" {
  for_each = var.budget_alert_email != "" ? [1] : []
  content {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_alert_email]
  }
}
```

---

### Athena partition projection `injected` — queries require a static WHERE clause

**Problem:** Glue tables configured with `projection.partition_ts.type = injected`
require that every Athena query include a static equality condition on the
partition column:

```
CONSTRAINT_VIOLATION: For the injected projected partition column partition_ts,
the WHERE clause must contain only static equality conditions, and at least one
such condition must be present.
```

A query with only `LIMIT 10` and no `WHERE partition_ts = '...'` will always
fail, even though the syntax is valid SQL.

**Rule:** Before launching Athena queries in e2e or smoke tests, resolve the
actual `partition_ts` value from the S3 key of the Bronze object written by
this run. The key format is:

```
bronze/invoices/partition_ts=<YYYYMMDDHHMMSS>/<filename>.parquet
```

Extract the value and inject it as a static filter:

```python
resp = s3.list_objects_v2(Bucket=data_bucket, Prefix="bronze/invoices/")
for obj in resp.get("Contents", []):
    key = obj["Key"]
    if run_file_prefix in key and "partition_ts=" in key:
        partition_ts = key.split("partition_ts=")[1].split("/")[0]
        break

query = f"SELECT ... FROM {database}.{table} WHERE partition_ts = '{partition_ts}'"
```

The `partition_ts` is generated by the Lambda validator at execution time
(`processed_at.strftime("%Y%m%d%H%M%S")`), so it differs from the upload
timestamp by a few seconds — it cannot be predicted before the Lambda runs.

---

### Python 3.14 SSL regression — boto3 vs AWS CLI behavior

**Problem:** Python 3.14 introduced stricter `Basic Constraints` validation in
its SSL stack. Some AWS intermediate certificates do not mark this extension as
critical, causing Python to reject them:

```
SSL: CERTIFICATE_VERIFY_FAILED — unable to get local issuer certificate
```

This affects all boto3 calls (S3, Athena, CloudWatch, STS, Lambda). Upgrading
`certifi` does not fix it — the issue is in Python's validation logic, not the
CA bundle.

**The AWS CLI is unaffected** because it uses the OS trust store (Windows
Certificate Store / macOS Keychain) instead of Python's SSL stack. If boto3
calls fail with this error in Python 3.14, prefer using the AWS CLI via
subprocess for the affected operations, or downgrade to Python 3.12/3.13 where
this regression does not occur.

---

### Athena WorkGroup — `force_destroy = true` required for `terraform destroy`

**Problem:** `terraform destroy` fails with the following error when the Athena
WorkGroup contains saved named queries:

```
Error: deleting Athena WorkGroup (<name>): operation error Athena:
DeleteWorkGroup, InvalidRequestException: WorkGroup <name> is not empty
```

AWS blocks deletion of non-empty WorkGroups by default, even in ephemeral
lab environments.

**Rule:** always set `force_destroy = true` on every `aws_athena_workgroup`
resource so Terraform deletes all saved queries before removing the WorkGroup.

```hcl
resource "aws_athena_workgroup" "invoices" {
  name          = "${var.name_prefix}-invoices"
  state         = "ENABLED"
  force_destroy = true
  ...
}
```

This is consistent with the `force_delete = true` pattern already required on
ECR repositories and S3 buckets in ephemeral environments.
