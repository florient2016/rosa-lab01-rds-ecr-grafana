#!/usr/bin/env bash
# Shared helpers, sourced by every script.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GEN_DIR="${REPO_ROOT}/.generated"
TF_DIR="${REPO_ROOT}/terraform"
mkdir -p "${GEN_DIR}"

log()  { printf '\033[1;34m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
ok()   { printf '\033[1;32m[ OK ]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }

load_env() {
  local env_file="${REPO_ROOT}/config/lab.env"
  [[ -f "${env_file}" ]] || die "config/lab.env missing: cp config/lab.env.example config/lab.env"
  # shellcheck source=/dev/null
  source "${env_file}"
  : "${PROJECT:?}" "${AWS_REGION:?}" "${CLUSTER_NAME:?}" "${OWNER:?}"
  ENVIRONMENT="${ENVIRONMENT:-lab}"
  IMAGE_TAG="${IMAGE_TAG:-1.0.0}"
  CONTAINER_ENGINE="${CONTAINER_ENGINE:-podman}"
  DB_SUBNET_CIDRS="${DB_SUBNET_CIDRS:-[\"10.0.200.0/24\",\"10.0.201.0/24\"]}"
  export AWS_REGION AWS_DEFAULT_REGION="${AWS_REGION}"
  ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
  STATE_BUCKET="${PROJECT}-tfstate-${ACCOUNT_ID}-${AWS_REGION}"
  export PROJECT ENVIRONMENT OWNER CLUSTER_NAME IMAGE_TAG CONTAINER_ENGINE ACCOUNT_ID STATE_BUCKET DB_SUBNET_CIDRS
}

require() {
  local missing=0
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || { warn "missing command: $c"; missing=1; }
  done
  [[ ${missing} -eq 0 ]] || die "install the missing tools first"
}

# Creates the state bucket with terraform/00-bootstrap (idempotent).
bootstrap_state_bucket() {
  write_common_tfvars
  local stack="${TF_DIR}/00-bootstrap"
  log "Bootstrap: state bucket ${STATE_BUCKET}"
  terraform -chdir="${stack}" init -input=false
  terraform -chdir="${stack}" apply -input=false -auto-approve -var-file="${GEN_DIR}/common.tfvars.json"
  # S3 is eventually consistent for new buckets: wait until it answers.
  local _
  for _ in $(seq 1 12); do
    aws s3api head-bucket --bucket "${STATE_BUCKET}" >/dev/null 2>&1 && break
    sleep 5
  done
  ok "state bucket: ${STATE_BUCKET}"
}

# Makes sure the state bucket exists before any terraform init on the S3 backend.
ensure_state_bucket() {
  if aws s3api head-bucket --bucket "${STATE_BUCKET}" >/dev/null 2>&1; then
    return 0
  fi
  warn "state bucket ${STATE_BUCKET} not found: creating it now (00-bootstrap)"
  bootstrap_state_bucket
}

# tf_init <stack>: init a stack against the S3 backend (one state key per stack).
tf_init() {
  local stack="$1"
  ensure_state_bucket
  terraform -chdir="${TF_DIR}/${stack}" init -input=false -reconfigure \
    -backend-config="bucket=${STATE_BUCKET}" \
    -backend-config="key=${PROJECT}/${stack}/terraform.tfstate" \
    -backend-config="region=${AWS_REGION}" \
    -backend-config="encrypt=true" \
    -backend-config="use_lockfile=true"
}

tf_output_json() {
  terraform -chdir="${TF_DIR}/$1" output -json
}

# Common variables passed to every stack.
write_common_tfvars() {
  jq -n \
    --arg project "${PROJECT}" --arg environment "${ENVIRONMENT}" \
    --arg owner "${OWNER}" --arg aws_region "${AWS_REGION}" \
    '{project:$project, environment:$environment, owner:$owner, aws_region:$aws_region}' \
    > "${GEN_DIR}/common.tfvars.json"
}

# Cluster facts, read once from the ROSA API.
discover_cluster() {
  local out="${GEN_DIR}/cluster.json"
  log "Reading cluster ${CLUSTER_NAME} from ROSA"
  rosa describe cluster -c "${CLUSTER_NAME}" -o json > "${out}"
  [[ "$(jq -r '.hypershift.enabled // false' "${out}")" == "true" ]] || warn "cluster is not HCP, the lab was written for ROSA HCP"
  [[ "$(jq -r '.region.id' "${out}")" == "${AWS_REGION}" ]] || die "cluster region differs from AWS_REGION"
}

# Keep only the subnets whose route table has no Internet Gateway route.
private_subnets() {
  local s rt
  for s in $(jq -r '.aws.subnet_ids[]' "${GEN_DIR}/cluster.json"); do
    rt="$(aws ec2 describe-route-tables --filters "Name=association.subnet-id,Values=${s}" \
          --query 'RouteTables[0].Routes[?GatewayId!=null && starts_with(GatewayId, `igw-`)] | length(@)' --output text)"
    if [[ "${rt}" == "None" ]]; then
      # No explicit association: the subnet uses the VPC main route table.
      local vpc
      vpc="$(aws ec2 describe-subnets --subnet-ids "${s}" --query 'Subnets[0].VpcId' --output text)"
      rt="$(aws ec2 describe-route-tables --filters "Name=vpc-id,Values=${vpc}" "Name=association.main,Values=true" \
            --query 'RouteTables[0].Routes[?GatewayId!=null && starts_with(GatewayId, `igw-`)] | length(@)' --output text)"
    fi
    [[ "${rt}" == "0" ]] && echo "${s}"
  done
}
