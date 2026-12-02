terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }
  # The bootstrap stack keeps its own state locally (chicken and egg):
  # it creates the bucket that stores the state of every other stack.
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project
      Stack       = "${var.project}-infra"
      Environment = var.environment
      Owner       = var.owner
      ManagedBy   = "terraform"
      Component   = "tfstate"
    }
  }
}
