# Framework Specification

## Project Structure

```text
project/
├── specs/          # Functional and platform specifications (source of truth)
├── infra/          # Terraform modules, one subdirectory per AWS service
├── src/            # Lambda handler code, contracts, config, data generators
├── docker/         # Dockerfile for the Lambda container image
├── scripts/        # Build, push, and utility scripts
├── tests/          # Unit tests (pytest) and AWS smoke/E2E tests (Python + PowerShell)
├── docs/           # Architecture decisions and incident reports
├── data/           # Sample input data for demo and testing (gitignored — generate with `python src/data_gen/generate_invoices.py --size 100 --seed 42`)
└── logs/           # E2E test run artifacts (gitignored)
```

## Infrastructure Structure

```text
infra/
├── s3/             # Data bucket + Athena results bucket
├── ecr/            # Single ECR repository for all Lambda images
├── iam/            # Shared Lambda execution role and policies
├── lambda/         # 3 Lambda functions, 3 DLQs, S3 triggers (for_each pattern)
├── glue/           # Glue catalog database + 4 external tables
├── athena/         # Athena workgroup with cost guardrail
└── monitoring/     # 3 CloudWatch log groups + 3 error alarms
```

## Source Structure

```text
src/
├── jobs/
│   ├── validator.py          # invoice-validator handler (Landing -> Bronze + Rejected)
│   ├── bronze_to_silver.py   # invoice-bronze-to-silver handler (Bronze -> Silver)
│   ├── silver_to_gold.py     # invoice-silver-to-gold handler (Silver -> Gold)
│   └── invoice_handler.py    # backward-compat shim (re-exports from validator.py)
├── contracts/
│   └── invoices_contract.json
├── config/
│   └── invoice_job_config.yaml
├── data_gen/
│   └── generate_invoices.py
└── requirements-lambda.txt   # Runtime deps for the container image
```

## Test Structure

```text
tests/
├── test_handler.py             # Unit: validator via invoice_handler shim
├── test_bronze_to_silver.py    # Unit: Bronze->Silver enrichment
├── test_silver_to_gold.py      # Unit: Silver->Gold aggregation
├── test_validation.py          # Unit: contract validation rules
├── test_data_gen.py            # Unit: synthetic data generator
├── aws_session.py              # boto3 session helper (verify=False workaround for Python 3.14)
└── aws/
    ├── smoke/
    │   ├── e2e_medallion.py    # E2E (primary): full chain + S3 + Athena + CloudWatch logs (Python)
    │   ├── e2e_medallion.ps1   # E2E (optional): PowerShell equivalent
    │   ├── smoke_s3.ps1
    │   ├── smoke_cloudwatch.ps1
    │   └── smoke_invoke.ps1
    ├── precheck/               # Resource existence, IAM, tags, budget checks (PowerShell)
    └── gitbash/                # Bash equivalents for CI/Linux
```

## Framework Principles

### Modular First

Every AWS service must have its own infrastructure module.

### Reproducibility

Projects must be deployable from source control.

### Documentation

Architecture decisions must be documented.

### Cost Awareness

Projects must support complete teardown.
