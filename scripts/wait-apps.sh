#!/usr/bin/env bash
# Waits until every Argo CD Application is Synced and Healthy (plan §6, step 7).
# Usage: wait-apps.sh [timeout-seconds]   (KUBECONFIG must point at the cluster)
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq

timeout="${1:-900}"
export KUBECONFIG="${KUBECONFIG:-$KUBECONFIG_FILE}"

apps_status() {
  kubectl -n argocd get applications -o json 2>/dev/null \
    | jq -r '.items[] | [.metadata.name, (.status.sync.status // "-"), (.status.health.status // "-")] | @tsv'
}

log "Waiting for every Application to be Synced and Healthy (timeout ${timeout}s)"
deadline=$((SECONDS + timeout))
while :; do
  status="$(apps_status)"
  if [ -n "$status" ] && ! grep -qvE $'\tSynced\tHealthy$' <<<"$status"; then
    log "All Applications Synced and Healthy:"
    column -t <<<"$status" | sed 's/^/    /'
    exit 0
  fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    warn "Timed out. Current state:"
    column -t <<<"${status:-no applications}" | sed 's/^/    /' >&2
    die "some Applications are not Synced/Healthy (inspect: kubectl -n argocd get applications)"
  fi
  sleep 10
done
