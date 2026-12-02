variable "project" {
  type = string
}

variable "environment" {
  type    = string
  default = "lab"
}

variable "owner" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "cluster_name" {
  type = string
}

variable "state_bucket" {
  description = "Bucket that holds the 10-infra state (read through terraform_remote_state)."
  type        = string
}

variable "oidc_endpoint_url" {
  description = "OIDC issuer of the ROSA HCP cluster, e.g. https://oidc.op1.openshiftapps.com/abc123."
  type        = string
}

variable "worker_role_arn" {
  description = "IAM role of the ROSA worker nodes (from rosa describe cluster)."
  type        = string
}

variable "attach_ecr_pull_to_worker_role" {
  description = "Attach AmazonEC2ContainerRegistryReadOnly to the worker role so the kubelet can pull from ECR without pull secret. Note: the worker role may be shared by other clusters using the same account roles prefix."
  type        = bool
  default     = true
}

variable "app_namespace" {
  type    = string
  default = "lab01-app"
}

variable "app_service_account" {
  type    = string
  default = "notes-api"
}

variable "monitoring_namespace" {
  type    = string
  default = "lab01-monitoring"
}

variable "grafana_service_account" {
  description = "Service account created by the Grafana Operator for the Grafana CR named grafana."
  type        = string
  default     = "grafana-sa"
}

variable "ecr_repository_name" {
  type    = string
  default = "notes-api"
}
