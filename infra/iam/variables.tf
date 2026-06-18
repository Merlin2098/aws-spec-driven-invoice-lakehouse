variable "name_prefix" {
  description = "Name prefix for IAM resources."
  type        = string
}

variable "tags" {
  description = "Tags applied to all IAM resources."
  type        = map(string)
}

variable "data_bucket_arn" {
  description = "ARN of the single S3 data bucket (landing, bronze, silver, rejected layers)."
  type        = string
}


variable "ecr_repository_arn" {
  description = "ARN of the ECR repository hosting the Lambda image. Used to scope the ecr:GetDownloadUrlForLayer and ecr:BatchGetImage permissions."
  type        = string
}
