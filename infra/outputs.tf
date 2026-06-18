output "ecr_repository_url" {
  description = "ECR repository URL. Use as the image URI prefix when building and pushing the Lambda image."
  value       = module.ecr.repository_url
}

output "ecr_repository_name" {
  description = "ECR repository name."
  value       = module.ecr.repository_name
}

output "budget_name" {
  description = "AWS Budget name for monthly cost governance."
  value       = aws_budgets_budget.monthly.name
}

output "budget_alert_sns_arn" {
  description = "SNS topic ARN for budget alerts. Empty string when no alert email is configured."
  value       = var.budget_alert_email != "" ? aws_sns_topic.budget_alerts[0].arn : ""
}

# --- S3 module outputs ---

output "data_bucket_name" {
  description = "S3 data bucket name (holds landing, bronze, silver, and rejected layers)."
  value       = module.s3.data_bucket_name
}

output "athena_results_bucket_name" {
  description = "S3 Athena results bucket name."
  value       = module.s3.athena_results_bucket_name
}

# --- Monitoring module outputs ---

output "log_group_name" {
  description = "CloudWatch log group name for the Lambda function."
  value       = module.monitoring.log_group_name
}

output "log_group_arn" {
  description = "CloudWatch log group ARN for the Lambda function."
  value       = module.monitoring.log_group_arn
}

# --- IAM module outputs ---

output "lambda_execution_role_arn" {
  description = "ARN of the Lambda execution IAM role."
  value       = module.iam.lambda_execution_role_arn
}

# --- Lambda module outputs ---

output "lambda_validator_function_name" {
  description = "Name of the invoice-validator Lambda function."
  value       = module.lambda.validator_function_name
}

output "lambda_validator_function_arn" {
  description = "ARN of the invoice-validator Lambda function."
  value       = module.lambda.validator_function_arn
}

output "lambda_bronze_to_silver_function_name" {
  description = "Name of the invoice-bronze-to-silver Lambda function."
  value       = module.lambda.bronze_to_silver_function_name
}

output "lambda_silver_to_gold_function_name" {
  description = "Name of the invoice-silver-to-gold Lambda function."
  value       = module.lambda.silver_to_gold_function_name
}

output "lambda_validator_dlq_arn" {
  description = "ARN of the invoice-validator dead-letter SQS queue."
  value       = module.lambda.validator_dlq_arn
}

# --- Glue module outputs ---

output "glue_database_name" {
  description = "Glue catalog database name."
  value       = module.glue.database_name
}

output "glue_landing_table_name" {
  description = "Glue catalog table for the Landing layer (raw CSV)."
  value       = module.glue.landing_table_name
}

output "glue_bronze_table_name" {
  description = "Glue catalog table for the Bronze layer."
  value       = module.glue.bronze_table_name
}

output "glue_silver_table_name" {
  description = "Glue catalog table for the Silver layer."
  value       = module.glue.silver_table_name
}

output "glue_gold_table_name" {
  description = "Glue catalog table for the Gold layer (aggregated KPIs)."
  value       = module.glue.gold_table_name
}

# --- Athena module outputs ---

output "athena_workgroup_name" {
  description = "Athena workgroup name."
  value       = module.athena.workgroup_name
}

output "athena_workgroup_arn" {
  description = "Athena workgroup ARN."
  value       = module.athena.workgroup_arn
}
