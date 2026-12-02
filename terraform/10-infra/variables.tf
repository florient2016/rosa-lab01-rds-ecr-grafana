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

# ---- Values discovered from the ROSA cluster by scripts/20-infra.sh ----

variable "cluster_name" {
  description = "Name of the existing ROSA HCP cluster."
  type        = string
}

variable "cluster_private_subnet_ids" {
  description = "Private subnets of the ROSA cluster (worker nodes live here)."
  type        = list(string)

  validation {
    condition     = length(var.cluster_private_subnet_ids) >= 1
    error_message = "At least one private subnet of the cluster is required."
  }
}

# ---- Data tier ----

variable "db_subnet_cidrs" {
  description = "Two free CIDRs inside the cluster VPC for the dedicated database subnets (one per AZ, RDS requires two AZs)."
  type        = list(string)
  default     = ["10.0.200.0/24", "10.0.201.0/24"]

  validation {
    condition     = length(var.db_subnet_cidrs) >= 2
    error_message = "RDS subnet groups need at least two subnets in two AZs."
  }
}

variable "db_engine_version" {
  description = "PostgreSQL major or major.minor version."
  type        = string
  default     = "16"
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "db_allocated_storage" {
  description = "Initial storage in GiB."
  type        = number
  default     = 20
}

variable "db_max_allocated_storage" {
  description = "Storage autoscaling ceiling in GiB."
  type        = number
  default     = 50
}

variable "db_multi_az" {
  description = "Multi-AZ standby. true for production, false keeps the lab cheap."
  type        = bool
  default     = false
}

variable "db_name" {
  type    = string
  default = "appdb"
}

variable "db_username" {
  type    = string
  default = "appadmin"
}

variable "db_backup_retention_days" {
  type    = number
  default = 1
}

# ---- Bastion ----

variable "bastion_instance_type" {
  type    = string
  default = "t3.micro"
}

variable "enable_bastion" {
  description = "Create the SSM-only EC2 bastion."
  type        = bool
  default     = true
}
