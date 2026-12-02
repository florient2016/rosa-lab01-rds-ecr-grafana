#!/usr/bin/env bash
# Data tier and bastion: RDS PostgreSQL, S3 app bucket, DB subnets, SSM bastion.
# Usage: 20-infra.sh [plan]
source "$(dirname "$0")/lib.sh"
load_env
write_common_tfvars
discover_cluster

mapfile -t priv < <(private_subnets)
[[ ${#priv[@]} -ge 1 ]] || die "no private subnet found for the cluster"
log "Cluster private subnets: ${priv[*]}"

jq -n --arg cluster "${CLUSTER_NAME}" --argjson cidrs "${DB_SUBNET_CIDRS}" \
  --argjson subnets "$(printf '%s\n' "${priv[@]}" | jq -R . | jq -s .)" \
  '{cluster_name:$cluster, cluster_private_subnet_ids:$subnets, db_subnet_cidrs:$cidrs}' \
  > "${GEN_DIR}/infra.tfvars.json"

tf_init 10-infra
args=(-input=false -var-file="${GEN_DIR}/common.tfvars.json" -var-file="${GEN_DIR}/infra.tfvars.json")
if [[ "${1:-apply}" == "plan" ]]; then
  terraform -chdir="${TF_DIR}/10-infra" plan "${args[@]}"
  exit 0
fi
log "Applying 10-infra (RDS takes about 10 minutes)"
terraform -chdir="${TF_DIR}/10-infra" apply -auto-approve "${args[@]}"
tf_output_json 10-infra > "${GEN_DIR}/infra-outputs.json"
ok "RDS endpoint: $(jq -r .rds_endpoint.value "${GEN_DIR}/infra-outputs.json")"
