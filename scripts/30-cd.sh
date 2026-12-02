#!/usr/bin/env bash
# CD layer on AWS: ECR repository, pod IAM roles (STS), ECR pull for workers,
# then build and push the application image.
# Usage: 30-cd.sh [plan]
source "$(dirname "$0")/lib.sh"
load_env
write_common_tfvars
[[ -f "${GEN_DIR}/cluster.json" ]] || discover_cluster

jq -n --arg cluster "${CLUSTER_NAME}" --arg bucket "${STATE_BUCKET}" \
  --arg oidc "$(jq -r '.aws.sts.oidc_endpoint_url' "${GEN_DIR}/cluster.json")" \
  --arg worker "$(jq -r '.aws.sts.instance_iam_roles.worker_role_arn' "${GEN_DIR}/cluster.json")" \
  --arg app_ns "${PROJECT}-app" --arg mon_ns "${PROJECT}-monitoring" \
  '{cluster_name:$cluster, state_bucket:$bucket, oidc_endpoint_url:$oidc, worker_role_arn:$worker,
    app_namespace:$app_ns, monitoring_namespace:$mon_ns}' \
  > "${GEN_DIR}/cd.tfvars.json"
jq -e '.oidc_endpoint_url != "null" and .worker_role_arn != "null"' "${GEN_DIR}/cd.tfvars.json" >/dev/null \
  || die "could not read OIDC endpoint or worker role from rosa describe cluster"

tf_init 20-cd
args=(-input=false -var-file="${GEN_DIR}/common.tfvars.json" -var-file="${GEN_DIR}/cd.tfvars.json")
if [[ "${1:-apply}" == "plan" ]]; then
  terraform -chdir="${TF_DIR}/20-cd" plan "${args[@]}"
  exit 0
fi
terraform -chdir="${TF_DIR}/20-cd" apply -auto-approve "${args[@]}"
tf_output_json 20-cd > "${GEN_DIR}/cd-outputs.json"

repo_url="$(jq -r .ecr_repository_url.value "${GEN_DIR}/cd-outputs.json")"
registry="$(jq -r .ecr_registry.value "${GEN_DIR}/cd-outputs.json")"
image="${repo_url}:${IMAGE_TAG}"

if aws ecr describe-images --repository-name "${repo_url#*/}" --image-ids imageTag="${IMAGE_TAG}" >/dev/null 2>&1; then
  ok "image ${image} already in ECR (immutable tags), skipping build"
  exit 0
fi

log "Building ${image}"
aws ecr get-login-password | "${CONTAINER_ENGINE}" login --username AWS --password-stdin "${registry}"
"${CONTAINER_ENGINE}" build --platform linux/amd64 -t "${image}" -f "${REPO_ROOT}/app/Containerfile" "${REPO_ROOT}/app"
"${CONTAINER_ENGINE}" push "${image}"
ok "pushed ${image}"
