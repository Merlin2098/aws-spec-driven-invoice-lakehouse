output "validator_function_name" {
  description = "Name of the invoice-validator Lambda function."
  value       = aws_lambda_function.pipeline["validator"].function_name
}

output "validator_function_arn" {
  description = "ARN of the invoice-validator Lambda function."
  value       = aws_lambda_function.pipeline["validator"].arn
}

output "bronze_to_silver_function_name" {
  description = "Name of the invoice-bronze-to-silver Lambda function."
  value       = aws_lambda_function.pipeline["bronze_to_silver"].function_name
}

output "bronze_to_silver_function_arn" {
  description = "ARN of the invoice-bronze-to-silver Lambda function."
  value       = aws_lambda_function.pipeline["bronze_to_silver"].arn
}

output "silver_to_gold_function_name" {
  description = "Name of the invoice-silver-to-gold Lambda function."
  value       = aws_lambda_function.pipeline["silver_to_gold"].function_name
}

output "silver_to_gold_function_arn" {
  description = "ARN of the invoice-silver-to-gold Lambda function."
  value       = aws_lambda_function.pipeline["silver_to_gold"].arn
}

output "validator_dlq_arn" {
  description = "ARN of the invoice-validator dead-letter SQS queue."
  value       = aws_sqs_queue.dlq["validator"].arn
}

output "bronze_to_silver_dlq_arn" {
  description = "ARN of the invoice-bronze-to-silver dead-letter SQS queue."
  value       = aws_sqs_queue.dlq["bronze_to_silver"].arn
}

output "silver_to_gold_dlq_arn" {
  description = "ARN of the invoice-silver-to-gold dead-letter SQS queue."
  value       = aws_sqs_queue.dlq["silver_to_gold"].arn
}

output "resource_arn" {
  description = "ARN of the invoice-validator Lambda function (SPEC-009 standard output)."
  value       = aws_lambda_function.pipeline["validator"].arn
}
