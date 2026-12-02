locals {
  name_prefix = "${var.project}-cd"
  oidc_host   = trimprefix(var.oidc_endpoint_url, "https://")

  common_tags = {
    Project     = var.project
    Stack       = "${var.project}-cd"
    Environment = var.environment
    Owner       = var.owner
    Cluster     = var.cluster_name
    ManagedBy   = "terraform"
  }

  infra = data.terraform_remote_state.infra.outputs
}
