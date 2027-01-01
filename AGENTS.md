# AGENTS.md

Rules for AI agents working in this repository. Start with [README.md](README.md)
for what the project does; `specs/` is the source of truth for its behaviour.

## Never without explicit approval

- `terraform apply`, `terraform destroy` or any change to `terraform.tfstate`
- Overwriting or deleting user data

## Ask first

- IAM, Terraform module or data contract changes
- New paid AWS services, budget limits or alert emails
- Deleting log groups or reducing their retention

## Infrastructure rules

- Every resource carries `local.common_tags`.
- Every log group is declared explicitly and sets `retention_in_days`.
- S3 versioning stays off unless requested.
- If a permission targets an ARN known only in module B, declare the
  `aws_iam_role_policy` in module B (example: the Lambda DLQs).
- Scripts read resource names from `terraform output`, never hardcoded.

## Code

- Look for an existing implementation before adding a file.
- Update the matching spec when behaviour changes.
- Run `make test` and `make lint` before finishing.
