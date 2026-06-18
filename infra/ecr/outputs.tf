output "repository_url" {
  description = "ECR repository URL (used as image_uri prefix in Lambda)."
  value       = aws_ecr_repository.lambda_image.repository_url
}

output "repository_arn" {
  description = "ECR repository ARN."
  value       = aws_ecr_repository.lambda_image.arn
}

output "repository_name" {
  description = "ECR repository name."
  value       = aws_ecr_repository.lambda_image.name
}

output "resource_arn" {
  description = "ECR repository ARN (SPEC-009 standard output)."
  value       = aws_ecr_repository.lambda_image.arn
}
