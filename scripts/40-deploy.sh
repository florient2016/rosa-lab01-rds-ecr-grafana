#!/usr/bin/env bash
# Deploys the application and the Grafana monitoring stack with Ansible.
# Usage: 40-deploy.sh [app|monitoring]   (default: both)
source "$(dirname "$0")/lib.sh"
load_env

for f in infra-outputs cd-outputs; do
  [[ -f "${GEN_DIR}/${f}.json" ]] || die "${f}.json missing, run 20-infra.sh and 30-cd.sh first"
done

# Flatten Terraform outputs into Ansible extra vars (tf_<name>).
jq -s '(.[0] + .[1]) | with_entries({key: ("tf_" + .key), value: .value.value})' \
  "${GEN_DIR}/infra-outputs.json" "${GEN_DIR}/cd-outputs.json" > "${GEN_DIR}/ansible-vars.json"

tags=()
[[ -n "${1:-}" ]] && tags=(--tags "$1")

cd "${REPO_ROOT}/ansible"
ansible-playbook deploy.yml "${tags[@]}" \
  -e "@${GEN_DIR}/ansible-vars.json" \
  -e "project=${PROJECT} owner=${OWNER} environment_name=${ENVIRONMENT} aws_region=${AWS_REGION} image_tag=${IMAGE_TAG} cluster_name=${CLUSTER_NAME}"
