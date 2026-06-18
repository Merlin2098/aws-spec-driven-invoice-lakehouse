output "data_bucket_name" {
  description = "Name of the S3 data bucket (holds landing, bronze, silver, and rejected layers)."
  value       = aws_s3_bucket.this["data"].bucket
}

output "data_bucket_arn" {
  description = "ARN of the S3 data bucket."
  value       = aws_s3_bucket.this["data"].arn
}

output "athena_results_bucket_name" {
  description = "Name of the S3 Athena results bucket."
  value       = aws_s3_bucket.this["athena_results"].bucket
}

output "athena_results_bucket_arn" {
  description = "ARN of the S3 Athena results bucket."
  value       = aws_s3_bucket.this["athena_results"].arn
}

output "resource_arn" {
  description = "Map of bucket ARNs (data, athena_results)."
  value = {
    for k, b in aws_s3_bucket.this : k => b.arn
  }
}
