variable "project" {
  description = "Short project name, used as prefix and in tags (e.g. lab01)."
  type        = string
}

variable "environment" {
  description = "Environment label used in tags."
  type        = string
  default     = "lab"
}

variable "owner" {
  description = "Owner tag value."
  type        = string
}

variable "aws_region" {
  description = "AWS region of the ROSA cluster."
  type        = string
}

variable "force_destroy" {
  description = "Allow terraform destroy to remove a non-empty state bucket (all versions). Keep true for disposable labs."
  type        = bool
  default     = true
}
