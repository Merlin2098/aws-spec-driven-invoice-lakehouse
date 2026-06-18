variable "name_prefix" {
  description = "Name prefix for Lambda resources."
  type        = string
}

variable "tags" {
  description = "Tags applied to all Lambda resources."
  type        = map(string)
}

variable "execution_role_arn" {
  description = "ARN of the IAM execution role for the Lambda functions."
  type        = string
}

variable "execution_role_name" {
  description = "Name of the IAM execution role (used to attach the DLQ inline policies)."
  type        = string
}

variable "ecr_repository_url" {
  description = "ECR repository URL (without tag). Combined with image_tag to form the Lambda image_uri."
  type        = string
}

variable "image_tag" {
  description = "Docker image tag to deploy (e.g. Git commit SHA). Must match a tag pushed to the ECR repository before terraform apply."
  type        = string
}

variable "timeout_seconds" {
  description = "Lambda function timeout in seconds (max 300 for this pipeline)."
  type        = number
  default     = 300
}

variable "memory_mb" {
  description = "Lambda function memory in MB."
  type        = number
  default     = 256
}

variable "data_bucket_name" {
  description = "Name of the S3 data bucket (landing, bronze, silver, gold, rejected layers)."
  type        = string
}

variable "data_bucket_arn" {
  description = "ARN of the S3 data bucket (used to scope Lambda permissions and S3 notifications)."
  type        = string
}

variable "log_group_name_validator" {
  description = "CloudWatch log group name for invoice-validator (pre-created by monitoring module)."
  type        = string
}

variable "log_group_name_bronze_to_silver" {
  description = "CloudWatch log group name for invoice-bronze-to-silver (pre-created by monitoring module)."
  type        = string
}

variable "log_group_name_silver_to_gold" {
  description = "CloudWatch log group name for invoice-silver-to-gold (pre-created by monitoring module)."
  type        = string
}
