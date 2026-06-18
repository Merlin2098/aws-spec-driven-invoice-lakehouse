variable "name_prefix" {
  description = "Name prefix for Glue resources."
  type        = string
}

variable "tags" {
  description = "Tags applied to all Glue resources."
  type        = map(string)
}

variable "data_bucket_name" {
  description = "Name of the S3 data bucket (holds bronze and silver layers)."
  type        = string
}

