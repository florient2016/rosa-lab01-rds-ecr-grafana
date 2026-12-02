locals {
  name_prefix = "${var.project}-infra"

  common_tags = {
    Project     = var.project
    Stack       = "${var.project}-infra"
    Environment = var.environment
    Owner       = var.owner
    Cluster     = var.cluster_name
    ManagedBy   = "terraform"
  }
}
