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
