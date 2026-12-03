#!/usr/bin/env bash
# Checks tools, AWS identity, ROSA and OpenShift sessions before anything is created.
source "$(dirname "$0")/lib.sh"

command -v ansible-playbook >/dev/null && command -v jq >/dev/null \
  || die "ansible or jq missing: run scripts/install-prereqs.sh (Linux/WSL) or scripts/windows/install-prereqs.ps1 (Windows)"
require aws terraform rosa oc jq ansible-playbook curl
load_env
command -v "${CONTAINER_ENGINE}" >/dev/null || die "${CONTAINER_ENGINE} not found"

tfv="$(terraform version -json | jq -r .terraform_version)"
[[ "$(printf '%s\n%s\n' 1.10.0 "${tfv}" | sort -V | head -1)" == "1.10.0" ]] \
  || die "Terraform >= 1.10 required (native S3 locking), found ${tfv}"
ok "terraform ${tfv}"

ok "AWS account ${ACCOUNT_ID} ($(aws sts get-caller-identity --query Arn --output text))"
rosa whoami >/dev/null || die "run: rosa login --use-auth-code (or --token)"
ok "rosa session"
rosa describe cluster -c "${CLUSTER_NAME}" >/dev/null || die "cluster ${CLUSTER_NAME} not found"
[[ "$(rosa describe cluster -c "${CLUSTER_NAME}" -o json | jq -r .state)" == "ready" ]] || die "cluster is not ready"
ok "cluster ${CLUSTER_NAME} ready"
oc whoami >/dev/null || die "run: oc login <api-url> (cluster-admin needed for the operator install)"
oc auth can-i create subscriptions.operators.coreos.com -A >/dev/null || die "current oc user cannot install operators"
ok "oc logged in as $(oc whoami)"

ansible-galaxy collection list kubernetes.core >/dev/null 2>&1 \
  || ansible-galaxy collection install -r "${REPO_ROOT}/ansible/requirements.yml"
ansible_py="$(ansible --version | sed -n 's/.*python version = .*(\(.*\))$/\1/p')"
"${ansible_py:-python3}" -c 'import kubernetes' 2>/dev/null \
  || die "python kubernetes client missing for ${ansible_py}: run scripts/install-prereqs.sh"
ok "ansible kubernetes.core ready"
