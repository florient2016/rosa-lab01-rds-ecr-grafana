#!/usr/bin/env bash
# Lists every AWS resource still tagged Project=<project>. Empty output = clean account.
source "$(dirname "$0")/lib.sh"
load_env

log "Resources still tagged Project=${PROJECT} in ${AWS_REGION}"
left="$(aws resourcegroupstaggingapi get-resources \
          --tag-filters "Key=Project,Values=${PROJECT}" \
          --query 'ResourceTagMappingList[].[ResourceARN, Tags[?Key==`Stack`].Value | [0]]' \
          --output text)"
# IAM is global and not always returned by the tagging API in every region.
roles="$(aws iam list-roles --query "Roles[?starts_with(RoleName, '${PROJECT}-')].Arn" --output text)"

if [[ -z "${left}" && ( -z "${roles}" || "${roles}" == "None" ) ]]; then
  ok "nothing left"
  exit 0
fi
[[ -n "${left}" ]] && printf '%s\n' "${left}"
# shellcheck disable=SC2086 # one role ARN per line
[[ -n "${roles}" && "${roles}" != "None" ]] && printf 'IAM role: %s\n' ${roles}
warn "resources above still exist (the tagging API can lag a few minutes after deletion)"
exit 1
