# tests/aws/ — AWS Smoke and Precheck Tests (SPEC-009)

Scripts that validate the deployed Invoice Lakehouse infrastructure.
All scripts read resource identifiers from `terraform output` — no names or ARNs are hardcoded.

## Prerequisites

- AWS CLI configured with credentials for the target account.
- `terraform apply` completed successfully in `infra/`.
- PowerShell 7+ (for `.ps1` scripts) or Bash (for `gitbash/precheck.sh`).

## Directory structure

```
tests/aws/
├── precheck/         # Validate resources exist before running smoke tests
│   ├── validate_iam.ps1       — IAM role + inline policies
│   ├── validate_tags.ps1      — Mandatory tags on Lambda function
│   ├── validate_budget.ps1    — Monthly AWS budget exists
│   └── smoke_resources.ps1    — All core resources (S3, Lambda, Glue, Athena, logs)
├── smoke/            # End-to-end functional tests
│   ├── smoke_s3.ps1           — Upload CSV → wait → verify Bronze + Rejected objects
│   ├── smoke_cloudwatch.ps1   — CloudWatch log group has streams after invocation
│   └── e2e_medallion.ps1      — Full Medallion E2E: all 4 layers + 3 Lambda logs
├── logs/             # Log and output export utilities
│   ├── download_cloudwatch_logs.ps1  — Download recent Lambda log events
│   └── export_pipeline_outputs.ps1   — Export terraform outputs to JSON
├── gitbash/          # Bash equivalents for CI / Linux
│   └── precheck.sh            — Full resource precheck in bash
└── README.md
```

## Recommended test order

```powershell
# 1. Validate all resources were created
./tests/aws/precheck/smoke_resources.ps1

# 2. Validate IAM role and policies
./tests/aws/precheck/validate_iam.ps1

# 3. Validate mandatory tags
./tests/aws/precheck/validate_tags.ps1

# 4. Validate budget
./tests/aws/precheck/validate_budget.ps1

# 5. Run end-to-end S3 smoke test (uploads a CSV and checks output layers)
./tests/aws/smoke/smoke_s3.ps1

# 6. Verify CloudWatch logs after invocation
./tests/aws/smoke/smoke_cloudwatch.ps1

# 7. Full Medallion E2E — uploads CSV, waits for all 3 Lambdas to chain,
#    verifies Bronze + Silver + Gold + Rejected, downloads all 3 Lambda logs
./tests/aws/smoke/e2e_medallion.ps1

# Optional: increase wait time if the 3-Lambda chain needs more time
./tests/aws/smoke/e2e_medallion.ps1 -WaitSeconds 120
```

## e2e_medallion output

Each run creates a timestamped folder under `logs/e2e/run_<YYYYMMDDHHMMSS>/`:

```
logs/e2e/run_20260617143022/
├── e2e_medallion.log               — human-readable run summary with PASS/FAIL per check
├── cloudwatch_validator.log        — CloudWatch events from invoice-validator
├── cloudwatch_bronze_to_silver.log — CloudWatch events from invoice-bronze-to-silver
├── cloudwatch_silver_to_gold.log   — CloudWatch events from invoice-silver-to-gold
├── athena_landing.csv              — Athena result: landing_invoices query
├── athena_bronze.csv               — Athena result: bronze_invoices query
├── athena_silver.csv               — Athena result: silver_invoices query
└── athena_gold.csv                 — Athena result: gold_invoices_summary query
```

### What the Athena section validates

| Table | Query scope | Assertion |
|---|---|---|
| `landing_invoices` | LIMIT 10 (no partition filter, CSV table) | Columns present, at least 1 row |
| `bronze_invoices` | `partition_date = today` | Columns present, at least 1 row |
| `silver_invoices` | `partition_date = today` | Columns present, including `amount_eur` and `invoice_month` |
| `gold_invoices_summary` | `partition_date = today` | Columns present; `e2ecustomer` row has `invoice_count = 2` |

## CI (Linux / Git Bash)

```bash
bash tests/aws/gitbash/precheck.sh
```
