output "log_group_name_validator" {
  description = "CloudWatch log group name for invoice-validator."
  value       = aws_cloudwatch_log_group.lambda["validator"].name
}

output "log_group_name_bronze_to_silver" {
  description = "CloudWatch log group name for invoice-bronze-to-silver."
  value       = aws_cloudwatch_log_group.lambda["bronze_to_silver"].name
}

output "log_group_name_silver_to_gold" {
  description = "CloudWatch log group name for invoice-silver-to-gold."
  value       = aws_cloudwatch_log_group.lambda["silver_to_gold"].name
}

output "log_group_arn_validator" {
  description = "CloudWatch log group ARN for invoice-validator."
  value       = aws_cloudwatch_log_group.lambda["validator"].arn
}

output "log_group_arn_bronze_to_silver" {
  description = "CloudWatch log group ARN for invoice-bronze-to-silver."
  value       = aws_cloudwatch_log_group.lambda["bronze_to_silver"].arn
}

output "log_group_arn_silver_to_gold" {
  description = "CloudWatch log group ARN for invoice-silver-to-gold."
  value       = aws_cloudwatch_log_group.lambda["silver_to_gold"].arn
}

output "resource_arn" {
  description = "CloudWatch log group ARN for invoice-validator (SPEC-009 standard output)."
  value       = aws_cloudwatch_log_group.lambda["validator"].arn
}

output "log_group_name" {
  description = "Alias for validator log group name (backward compatibility)."
  value       = aws_cloudwatch_log_group.lambda["validator"].name
}

output "log_group_arn" {
  description = "Alias for validator log group ARN (backward compatibility)."
  value       = aws_cloudwatch_log_group.lambda["validator"].arn
}

output "alarm_arn" {
  description = "ARN of the validator Lambda error CloudWatch alarm."
  value       = aws_cloudwatch_metric_alarm.lambda_errors["validator"].arn
}
