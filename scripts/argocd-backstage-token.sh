#!/usr/bin/env bash
# Generates the API token of Argo CD's read-only local account "backstage" and stores it
# in OpenBao at platform/backstage/argocd-token (plan §8, T10). Idempotent: if the path
# already exists it does nothing, so the token never rotates on its own (to rotate it,
# delete the path and run make up). Called by bootstrap.sh once Argo CD is synced: the
# account only exists after Argo CD applied platform/argocd/values.yaml.
# Never prints the admin password, the session or the token: they go through stdin.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq curl

export KUBECONFIG="$KUBECONFIG_FILE"
TOKEN_PATH=platform/backstage/argocd-token
ACCOUNT=backstage

if [ "$(values_cfg '.components.openbao.enabled')" != true ]; then
  warn "Argo CD token for the portal: OpenBao is not this environment's backend; skipped"
  exit 0
fi
if bao_path_exists "$TOKEN_PATH"; then
  log "Argo CD token for the portal: already in OpenBao (kept)"
  exit 0
fi

DOMAIN="$(cluster_cfg '.domain')"
INGRESS_IP="$(cluster_cfg '.ingressIP // ""')"
resolve=()
[ -n "$INGRESS_IP" ] && resolve=(--resolve "argocd.$DOMAIN:80:$INGRESS_IP")
api="http://argocd.$DOMAIN/api/v1"

# Argo CD manages itself (wave -3): give it up to 5 min to apply the account.
account_ready() { [ "$(kubectl -n argocd get configmap argocd-cm -o jsonpath='{.data.accounts\.backstage}' 2>/dev/null)" = apiKey ]; }
for _ in $(seq 60); do account_ready && break; sleep 5; done
if ! account_ready; then
  warn "Argo CD token for the portal: account '$ACCOUNT' not configured yet (platform/argocd/values.yaml not synced); skipped"
  exit 0
fi

# Admin session: the password goes from the Secret into the JSON body through stdin.
session="$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d \
  | jq -Rs '{username: "admin", password: .}' \
  | curl -sf --max-time 15 ${resolve[@]+"${resolve[@]}"} -H 'Content-Type: application/json' -d @- "$api/session" \
  | jq -r '.token // empty')" || true
[ -n "$session" ] || die "Argo CD token for the portal: could not open an admin session on $api"

# A token for the read-only account; the session goes in a header read from stdin.
token="$(printf 'header = "Authorization: Bearer %s"\n' "$session" \
  | curl -sf --max-time 15 -K - ${resolve[@]+"${resolve[@]}"} -H 'Content-Type: application/json' \
      -d '{"id": "kruzer-portal"}' "$api/account/$ACCOUNT/token" \
  | jq -r '.token // empty')" || true
unset session
[ -n "$token" ] || die "Argo CD token for the portal: Argo CD returned no token for account '$ACCOUNT'"
printf '%s' "$token" | bao_root "bao kv put -mount=secret $TOKEN_PATH token=- >/dev/null"
unset token

bao_path_exists "$TOKEN_PATH" || die "Argo CD token for the portal: not stored"
log "Argo CD token for the portal: generated for account '$ACCOUNT' and stored at $TOKEN_PATH (not shown)"
