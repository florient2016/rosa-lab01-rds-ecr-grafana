#!/usr/bin/env bash
# Full decommission, reverse order of creation.
#   99-destroy.sh               -> Kubernetes objects, 20-cd, 10-infra
#   99-destroy.sh --purge-state -> same, then the Terraform state bucket too
# The ROSA cluster itself is not touched (it is a prerequisite of the lab).
source "$(dirname "$0")/lib.sh"
load_env

purge_state=false
[[ "${1:-}" == "--purge-state" ]] && purge_state=true

log "About to destroy every resource of project ${PROJECT} in account ${ACCOUNT_ID} (${AWS_REGION})"
if [[ "${AUTO_APPROVE:-false}" != "true" ]]; then
  read -r -p "Type the project name (${PROJECT}) to confirm: " answer
  [[ "${answer}" == "${PROJECT}" ]] || die "aborted"
fi

# 1. Kubernetes side: app namespace (PVC -> EBS volume), Grafana, operator, cluster objects.
if oc whoami >/dev/null 2>&1; then
  log "Removing OpenShift objects"
  (cd "${REPO_ROOT}/ansible" && ansible-playbook destroy.yml -e "project=${PROJECT}")
else
  warn "not logged in with oc: skipping Kubernetes cleanup (EBS volumes of the PVC may remain)"
fi

write_common_tfvars

state_exists=true
if ! aws s3api head-bucket --bucket "${STATE_BUCKET}" >/dev/null 2>&1; then
  warn "state bucket ${STATE_BUCKET} not found: no Terraform state, skipping 20-cd and 10-infra"
  state_exists=false
fi

# 2. CD layer: ECR (images included), workload IAM roles, worker ECR policy.
if ${state_exists} && [[ -f "${GEN_DIR}/cd.tfvars.json" ]]; then
  log "Destroying 20-cd"
  tf_init 20-cd
  terraform -chdir="${TF_DIR}/20-cd" destroy -input=false -auto-approve \
    -var-file="${GEN_DIR}/common.tfvars.json" -var-file="${GEN_DIR}/cd.tfvars.json"
elif ${state_exists}; then
  warn ".generated/cd.tfvars.json missing: run 30-cd.sh plan once to regenerate it, then retry"
fi

# 3. Infra layer: RDS (no final snapshot), S3 app bucket, DB subnets, bastion.
if ${state_exists} && [[ -f "${GEN_DIR}/infra.tfvars.json" ]]; then
  log "Destroying 10-infra (RDS deletion takes several minutes)"
  tf_init 10-infra
  terraform -chdir="${TF_DIR}/10-infra" destroy -input=false -auto-approve \
    -var-file="${GEN_DIR}/common.tfvars.json" -var-file="${GEN_DIR}/infra.tfvars.json"
elif ${state_exists}; then
  warn ".generated/infra.tfvars.json missing: run 20-infra.sh plan once to regenerate it, then retry"
fi

# 4. State bucket, last, only on request.
if ${purge_state}; then
  log "Destroying the state bucket ${STATE_BUCKET}"
  terraform -chdir="${TF_DIR}/00-bootstrap" init -input=false
  terraform -chdir="${TF_DIR}/00-bootstrap" destroy -input=false -auto-approve \
    -var-file="${GEN_DIR}/common.tfvars.json"
  rm -rf "${GEN_DIR}"
fi

# Deletions (RDS, terminated instance, EBS) finish asynchronously: retry the check for up to 5 minutes.
for attempt in 1 2 3 4 5 6; do
  "${REPO_ROOT}/scripts/check-leftovers.sh" --clean && break
  [[ ${attempt} -lt 6 ]] && { log "waiting 60s for deletions in progress (${attempt}/5)"; sleep 60; }
done || true
ok "decommission finished"
