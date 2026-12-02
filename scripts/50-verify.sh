#!/usr/bin/env bash
# End to end check: API through the route, RDS row, S3 object, EBS audit log, metrics, Grafana.
source "$(dirname "$0")/lib.sh"
load_env
ns="${PROJECT}-app"

host="$(oc -n "${ns}" get route notes-api -o jsonpath='{.spec.host}')"
log "Waiting for readiness on https://${host}/readyz"
for _ in $(seq 1 30); do
  curl -sfk "https://${host}/readyz" >/dev/null && break
  sleep 10
done
curl -sfk "https://${host}/readyz" | jq . || die "application not ready"

id="$(curl -sfk -X POST -H 'Content-Type: application/json' \
      -d "{\"body\":\"hello from $(whoami) at $(date -Iseconds)\"}" "https://${host}/notes" | jq -r .id)"
ok "note created: ${id}"

curl -sfk "https://${host}/notes" | jq -e --arg id "${id}" 'any(.[]; .id == $id)' >/dev/null && ok "row found in PostgreSQL (RDS)"

bucket="$(jq -r .app_bucket_name.value "${GEN_DIR}/infra-outputs.json")"
aws s3api head-object --bucket "${bucket}" --key "notes/${id}.json" >/dev/null && ok "object found in s3://${bucket}/notes/${id}.json"

pod="$(oc -n "${ns}" get pod -l app=notes-api -o jsonpath='{.items[0].metadata.name}')"
oc -n "${ns}" exec "${pod}" -- grep -q "${id}" /data/audit.log && ok "audit line found on the EBS volume"

pv="$(oc -n "${ns}" get pvc notes-api-data -o jsonpath='{.spec.volumeName}')"
vol="$(oc get pv "${pv}" -o jsonpath='{.spec.csi.volumeHandle}')"
aws ec2 describe-volumes --volume-ids "${vol}" --query 'Volumes[0].Tags' --output table

curl -sfk "https://${host}/metrics" | grep -q notes_api_notes_created_total && ok "Prometheus metrics exposed"

ghost="$(oc -n "${PROJECT}-monitoring" get route grafana-route -o jsonpath='{.spec.host}' 2>/dev/null || true)"
[[ -n "${ghost}" ]] && ok "Grafana: https://${ghost} (admin password: oc -n ${PROJECT}-monitoring extract secret/grafana-admin-credentials --to=-)"
