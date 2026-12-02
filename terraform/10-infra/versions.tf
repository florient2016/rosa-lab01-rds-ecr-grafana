terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }

  # Partial configuration: bucket, key and region are passed by
  # scripts/20-infra.sh with -backend-config. use_lockfile enables the
  # native S3 state locking (Terraform >= 1.10), no DynamoDB table needed.
  backend "s3" {}
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.common_tags
  }
}
