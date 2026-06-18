variable "name_prefix" {
  description = "Name prefix for all bucket names (e.g. invoice-demo-dev)."
  type        = string
}

variable "account_id" {
  description = "AWS account ID used to ensure globally unique bucket names."
  type        = string
}

variable "tags" {
  description = "Tags applied to all buckets."
  type        = map(string)
}

variable "data_suffix" {
  description = "Suffix appended to the data bucket name (holds all medallion layers)."
  type        = string
  default     = "data"
}

variable "athena_results_suffix" {
  description = "Suffix appended to the Athena query results bucket name."
  type        = string
  default     = "athena-results"
}
