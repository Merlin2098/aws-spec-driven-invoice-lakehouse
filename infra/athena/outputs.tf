output "workgroup_name" {
  description = "Name of the Athena workgroup."
  value       = aws_athena_workgroup.invoices.name
}

output "workgroup_arn" {
  description = "ARN of the Athena workgroup."
  value       = aws_athena_workgroup.invoices.arn
}

output "resource_arn" {
  description = "ARN of the Athena workgroup (SPEC-009 standard output)."
  value       = aws_athena_workgroup.invoices.arn
}

output "log_group_name" {
  description = "Athena does not produce a dedicated log group; empty string placeholder."
  value       = ""
}

output "log_group_arn" {
  description = "Athena does not produce a dedicated log group; empty string placeholder."
  value       = ""
}
