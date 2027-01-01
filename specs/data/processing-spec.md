# Processing Specification

## Processing Model

Event-Driven — Medallion Chained Lambdas

Each layer of the Medallion architecture is handled by a **dedicated Lambda function**,
triggered by the S3 `ObjectCreated` event of the previous layer's output prefix.
All three functions share a **single ECR container image**; the entry point is overridden
per-function via `image_config { command = [...] }` in Terraform.

```
landing/incoming/*.csv
    └── S3 trigger → invoice-validator
                        ├── bronze/invoices/partition_ts=*/  ← S3 trigger → invoice-bronze-to-silver
                        │                                                        └── silver/invoices/partition_ts=*/  ← S3 trigger → invoice-silver-to-gold
                        │                                                                                                  └── gold/invoices_summary/partition_ts=*/
                        └── rejected/invoices/
```

**Rejected** exits the chain at the validator — it is not a Medallion layer.
**Gold** is the terminal layer — it has no outbound trigger.

## Lambda Functions

| Function | Handler | Trigger prefix | Trigger suffix |
|----------|---------|---------------|----------------|
| `invoice-validator` | `src.jobs.validator.handler` | `landing/incoming/` | — |
| `invoice-bronze-to-silver` | `src.jobs.bronze_to_silver.handler` | `bronze/invoices/` | `.parquet` |
| `invoice-silver-to-gold` | `src.jobs.silver_to_gold.handler` | `silver/invoices/` | `.parquet` |

## Triggers

### Service

Amazon S3

### Event

`s3:ObjectCreated:*`

### Loop Prevention

All four data layers (Landing, Bronze, Silver, Rejected, Gold) reside in the **same S3
data bucket**. Without safeguards, each Lambda write could retrigger a function.

Two-layer guard:

1. **S3 filter suffix (infrastructure):** The Bronze and Silver triggers apply
   `filter_suffix = ".parquet"`. Idempotency markers (`.marker`) and Rejected CSVs
   never match this suffix and therefore never invoke a downstream Lambda.
2. **Python prefix + suffix guard (defence-in-depth):** Each handler verifies the
   incoming S3 key prefix and suffix before processing, and returns early if they
   don't match.

### S3 notification singleton constraint

Terraform's `aws_s3_bucket_notification` only allows **one resource per bucket**.
All three `lambda_function` trigger blocks must be declared inside the same
`aws_s3_bucket_notification` resource in `infra/lambda/main.tf`.

### Terraform resources required for triggers

| Resource | Purpose |
|----------|---------|
| `aws_lambda_permission` × 3 | Grants S3 (`principal = "s3.amazonaws.com"`) invocation rights on each function; `source_arn` scoped to the data bucket |
| `aws_s3_bucket_notification` × 1 | Single resource containing all three `lambda_function` blocks with their respective prefix and suffix filters |

## Processing Engine

AWS Lambda (Python 3.12) — container image deployed from Amazon ECR.

## Input Formats

| Layer source | Format | Notes |
|---|---|---|
| Landing | CSV, header row, comma separator, UTF-8 | Columns: `invoice_id`, `invoice_date`, `customer_id`, `amount` |
| Bronze | Parquet | Read by `invoice-bronze-to-silver` |
| Silver | Parquet | Read by `invoice-silver-to-gold` |

## Idempotency

The `invoice-validator` uses the S3 object `ETag` as a deduplication key.
If the same file has already been processed (marker at
`bronze/invoices/_processed/{etag}.marker`), the handler exits with no writes.

The downstream handlers (`bronze-to-silver`, `silver-to-gold`) are idempotent by
nature: they always write to the same deterministic output key for a given input key,
so re-delivery of the same S3 event produces an identical overwrite.

## Workflows

### invoice-validator

1. Receive S3 event for a file under `landing/incoming/`.
2. Check ETag marker; skip if already processed.
3. Read CSV from S3.
4. Validate each row against the invoice contract (`src/contracts/invoices_contract.json`).
5. Split rows into `valid` and `invalid` lists.
6. Write `valid` rows as Parquet to **Bronze** (`bronze/invoices/partition_ts=YYYYMMDDHHMMSS/`).
7. Write `invalid` rows as CSV to **Rejected** (`rejected/invoices/`).
8. Write ETag marker to `bronze/invoices/_processed/{etag}.marker`.

### invoice-bronze-to-silver

1. Receive S3 event for a Parquet file under `bronze/invoices/`.
2. Guard: skip if key does not end in `.parquet`.
3. Read Bronze Parquet from S3.
4. Enrich rows: compute `amount_eur`, derive `invoice_month`, normalize `customer_id`.
5. Write enriched rows as Parquet to **Silver** (`silver/invoices/partition_ts=YYYYMMDDHHMMSS/`).

### invoice-silver-to-gold

1. Receive S3 event for a Parquet file under `silver/invoices/`.
2. Guard: skip if key does not end in `.parquet`.
3. Read Silver Parquet from S3.
4. Aggregate rows by `(customer_id, invoice_month)`.
5. Write aggregated rows as Parquet to **Gold** (`gold/invoices_summary/partition_ts=YYYYMMDDHHMMSS/`).

## Output Formats

| Layer    | Format  | Partition key |
| -------- | ------- | ------------- |
| Bronze   | Parquet | `partition_ts=YYYYMMDDHHMMSS` |
| Silver   | Parquet | `partition_ts=YYYYMMDDHHMMSS` |
| Gold     | Parquet | `partition_ts=YYYYMMDDHHMMSS` |
| Rejected | CSV     | none |

## Error Handling

| Failure scenario | Behavior |
|-----------------|----------|
| S3 read error | Lambda raises exception; S3 retries up to 2 times (AWS default async retry) |
| All rows invalid (validator) | Bronze/Gold write skipped; all rows go to Rejected; ETag marker written |
| Partial failure (write error) | Exception raised; ETag marker not written; retryable |
| Lambda timeout | S3 retries; idempotency marker prevents duplicate processing on retry |

Each Lambda has a **Dead Letter Queue (DLQ)** configured via `dead_letter_config`.

> **IAM requirement:** The `sqs:SendMessage` inline policy for each DLQ must live in
> the `lambda` module (where the DLQ ARN is known), attached to the shared execution
> role. Do **not** place it in the `iam` module — that creates a circular dependency.
