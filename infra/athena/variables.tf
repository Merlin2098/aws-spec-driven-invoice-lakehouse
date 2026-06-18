variable "name_prefix" {
  description = "Name prefix for Athena resources."
  type        = string
}

variable "tags" {
  description = "Tags applied to all Athena resources."
  type        = map(string)
}

variable "athena_results_bucket_name" {
  description = "Name of the S3 bucket for Athena query results."
  type        = string
}

variable "bytes_scanned_cutoff_per_query" {
  description = "Maximum bytes Athena may scan per query. Blocks accidental full-table scans."
  type        = number
  default     = 1073741824 # 1 GB
}
