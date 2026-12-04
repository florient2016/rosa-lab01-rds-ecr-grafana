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

# Database subnets: requested CIDRs if valid for this VPC, otherwise free /24 at the top of the VPC range.
vpc_id="$(aws ec2 describe-subnets --subnet-ids "${priv[0]}" --query 'Subnets[0].VpcId' --output text)"
vpc_cidrs="$(aws ec2 describe-vpcs --vpc-ids "${vpc_id}" \
  --query 'Vpcs[0].CidrBlockAssociationSet[?CidrBlockState.State==`associated`].CidrBlock' --output json)"
# Subnets created by this lab are excluded, so a re-run keeps the same CIDRs.
used_cidrs="$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=${vpc_id}" \
  --query "Subnets[?!(Tags[?Key=='Project' && Value=='${PROJECT}'] && Tags[?Key=='Tier' && Value=='data'])].CidrBlock" --output json)"
db_cidrs="$(python3 "${REPO_ROOT}/scripts/pick-db-cidrs.py" "${DB_SUBNET_CIDRS}" "${vpc_cidrs}" "${used_cidrs}")" \
  || die "cannot find free CIDRs for the database subnets in ${vpc_id} (${vpc_cidrs})"
log "VPC ${vpc_id} ${vpc_cidrs//[$'\n ']/} -> DB subnets ${db_cidrs}"

jq -n --arg cluster "${CLUSTER_NAME}" --argjson cidrs "${db_cidrs}" \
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
