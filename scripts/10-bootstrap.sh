#!/usr/bin/env bash
# Creates the S3 bucket that stores every Terraform state of the lab.
# Optional: 20-infra.sh and 30-cd.sh also create it automatically if missing.
source "$(dirname "$0")/lib.sh"
load_env
bootstrap_state_bucket
