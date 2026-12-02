#!/usr/bin/env bash
# Creates the S3 bucket that stores every Terraform state of the lab.
source "$(dirname "$0")/lib.sh"
load_env
write_common_tfvars

stack="${TF_DIR}/00-bootstrap"
log "Bootstrap: state bucket ${STATE_BUCKET}"
terraform -chdir="${stack}" init -input=false
terraform -chdir="${stack}" apply -input=false -auto-approve -var-file="${GEN_DIR}/common.tfvars.json"
ok "state bucket: $(terraform -chdir="${stack}" output -raw state_bucket)"
