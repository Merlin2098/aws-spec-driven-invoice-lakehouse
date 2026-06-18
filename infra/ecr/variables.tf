variable "name_prefix" {
  description = "Name prefix for ECR resources."
  type        = string
}

variable "tags" {
  description = "Tags applied to all ECR resources."
  type        = map(string)
}
