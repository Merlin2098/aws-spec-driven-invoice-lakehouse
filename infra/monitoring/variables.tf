variable "name_prefix" {
  description = "Name prefix for monitoring resources (used to derive Lambda function names)."
  type        = string
}

variable "tags" {
  description = "Tags applied to all monitoring resources."
  type        = map(string)
}

variable "log_retention_days" {
  description = "CloudWatch log retention in days."
  type        = number
  default     = 7
}

variable "alarm_error_threshold" {
  description = "Number of Lambda errors in the evaluation period to trigger the alarm."
  type        = number
  default     = 1
}

variable "alarm_evaluation_periods" {
  description = "Number of consecutive evaluation periods for the Lambda error alarm."
  type        = number
  default     = 1
}

variable "alarm_period_seconds" {
  description = "Evaluation period in seconds for the Lambda error alarm."
  type        = number
  default     = 300
}
