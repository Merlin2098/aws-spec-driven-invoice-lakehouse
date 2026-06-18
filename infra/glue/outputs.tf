output "database_name" {
  description = "Glue catalog database name."
  value       = aws_glue_catalog_database.invoices.name
}

output "bronze_table_name" {
  description = "Glue catalog table name for the Bronze layer."
  value       = aws_glue_catalog_table.bronze_invoices.name
}

output "silver_table_name" {
  description = "Glue catalog table name for the Silver layer."
  value       = aws_glue_catalog_table.silver_invoices.name
}

output "landing_table_name" {
  description = "Glue catalog table name for the Landing layer (raw CSV)."
  value       = aws_glue_catalog_table.landing_invoices.name
}

output "gold_table_name" {
  description = "Glue catalog table name for the Gold layer (aggregated KPIs)."
  value       = aws_glue_catalog_table.gold_invoices_summary.name
}

output "resource_arn" {
  description = "ARN of the Glue catalog database (SPEC-009 standard output)."
  value       = "arn:aws:glue:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:database/${aws_glue_catalog_database.invoices.name}"
}

output "log_group_name" {
  description = "Glue does not produce a dedicated log group in this module; empty string placeholder."
  value       = ""
}

output "log_group_arn" {
  description = "Glue does not produce a dedicated log group in this module; empty string placeholder."
  value       = ""
}

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}
