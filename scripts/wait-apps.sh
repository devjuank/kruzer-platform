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

# Argo CD polls Git every ~3 min: first wait until the root app has seen the
# latest commit of the tracked branch, so we don't report success on an old state.
revision="$(values_cfg '.repo.revision')"
head="$(git -C "$REPO_ROOT" ls-remote origin "refs/heads/$revision" 2>/dev/null | cut -f1 || true)"
root_at_head() { [ -z "$head" ] || [ "$(kubectl -n argocd get application root -o jsonpath='{.status.sync.revision}' 2>/dev/null)" = "$head" ]; }

log "Waiting for every Application to be Synced and Healthy at ${head:0:7} (timeout ${timeout}s)"
deadline=$((SECONDS + timeout))
while :; do
  status="$(apps_status)"
  if root_at_head && [ -n "$status" ] && ! grep -qvE $'\tSynced\tHealthy$' <<<"$status"; then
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
