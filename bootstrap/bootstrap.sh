#!/usr/bin/env bash
# Platform layer bootstrap (plan §6). Provider-agnostic: it only reads the infra
# contract (~/.kruzer/<env>/kubeconfig + cluster.yaml) and clusters/<env>/values.yaml.
# Steps (each idempotent):
#   1. deploy key  → read-only SSH key for Argo CD, registered on GitHub
#   2. Argo CD     → first install only (helm template | kubectl apply); then it manages itself
#   3. repo secret → Argo CD reads this private repo with the deploy key
#   4. root app    → app of apps, with the infra contract values injected
#   5. OpenBao     → init, unseal, config and seed (only if enabled in the env)
#   6. wait        → every Application Synced and Healthy
#   7. secrets     → every ExternalSecret synced (ESO backs off while the backend is sealed)
# Never prints private keys, tokens or passwords.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/../scripts/lib.sh"
require_tools ssh-keygen git yq helm kubectl jq

export KUBECONFIG="$KUBECONFIG_FILE"
[ -f "$KUBECONFIG" ] || die "no kubeconfig at $KUBECONFIG: run 'make infra-up ENV=$ENV' first"
DOMAIN="$(cluster_cfg '.domain')"
INGRESS_IP="$(cluster_cfg '.ingressIP // ""')"
REVISION="$(values_cfg '.repo.revision')"

REPO_URL="$(platform_repo_url)"     # derived from github.owner + repo.name
REPO_SLUG="$(platform_repo_slug)"
DEPLOY_KEY="$KRUZER_HOME/deploy-key"
DEPLOY_KEY_TITLE="kruzer-argocd (read-only)"

# --- 1. Deploy key -------------------------------------------------------------
step_deploy_key() {
  ensure_private_dir "$KRUZER_HOME"
  if [ ! -f "$DEPLOY_KEY" ]; then
    log "Generating deploy key at $DEPLOY_KEY"
    ssh-keygen -q -t ed25519 -N "" -C "kruzer-argocd" -f "$DEPLOY_KEY"
  fi
  chmod 600 "$DEPLOY_KEY"

  local pub registered
  pub="$(cut -d' ' -f1,2 "$DEPLOY_KEY.pub")"   # public part only: type + key

  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    registered="$(gh api "repos/$REPO_SLUG/keys" --jq ".[] | select(.key == \"$pub\") | .read_only")"
    case "$registered" in
      true)  log "Deploy key already registered on $REPO_SLUG (read-only)" ;;
      false) die "the deploy key is registered on $REPO_SLUG WITH WRITE ACCESS: remove it on GitHub and run again" ;;
      *)     log "Registering deploy key on $REPO_SLUG (read-only)"
             gh repo deploy-key add "$DEPLOY_KEY.pub" --repo "$REPO_SLUG" --title "$DEPLOY_KEY_TITLE" >/dev/null ;;
    esac
  else
    warn "gh is not authenticated: register the deploy key by hand (read-only):"
    warn "  GitHub → $REPO_SLUG → Settings → Deploy keys → Add, paste the PUBLIC key:"
    cat "$DEPLOY_KEY.pub" >&2
    die "then run this again"
  fi

  # Prove the key can read the repo (the same access Argo CD will have).
  GIT_SSH_COMMAND="ssh -i $DEPLOY_KEY -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$KRUZER_HOME/known_hosts" \
    git ls-remote "$REPO_URL" HEAD >/dev/null \
    || die "the deploy key cannot read $REPO_URL (GitHub may take a few seconds after registering it: run again)"
  log "Deploy key can read $REPO_URL"
}

# --- 2. Argo CD (first install only) ---------------------------------------------
# helm template (not helm install): no Helm release competes with Argo CD, which
# adopts these resources when the "argocd" Application syncs the same chart + values.
step_argocd() {
  if kubectl -n argocd get deploy argocd-server >/dev/null 2>&1 && [ "${FORCE:-0}" != 1 ]; then
    log "Argo CD already installed: it manages itself from Git (FORCE=1 reinstalls)"
    return
  fi
  local repo chart version override=()
  repo="$(values_cfg '.components.argocd.repo')"
  chart="$(values_cfg '.components.argocd.chart')"
  version="$(values_cfg '.components.argocd.version')"
  [ -f "$CLUSTER_DIR/overrides/argocd.yaml" ] && override=(-f "$CLUSTER_DIR/overrides/argocd.yaml")

  log "Installing Argo CD (chart $chart $version)"
  kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  helm template argocd "$chart" --repo "$repo" --version "$version" --namespace argocd \
      -f "$REPO_ROOT/platform/argocd/values.yaml" ${override[@]+"${override[@]}"} \
      --set "global.domain=argocd.$DOMAIN" \
    | kubectl apply --server-side --force-conflicts -n argocd -f - >/dev/null
  kubectl -n argocd rollout status deploy/argocd-server --timeout=300s >/dev/null
  kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=300s >/dev/null
  kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=300s >/dev/null
  log "Argo CD is running"
}

# --- 3. Repository secret ----------------------------------------------------------
# Built in memory and applied server-side: the private key is never printed and no
# last-applied annotation copies it.
step_repo_secret() {
  log "Configuring Argo CD access to $REPO_URL (deploy key)"
  kubectl -n argocd create secret generic repo-kruzer-platform \
      --from-literal=type=git \
      --from-literal=url="$REPO_URL" \
      --from-file=sshPrivateKey="$DEPLOY_KEY" \
      --dry-run=client -o json \
    | jq '.metadata.labels["argocd.argoproj.io/secret-type"] = "repository"' \
    | kubectl apply --server-side --force-conflicts --field-manager=kruzer-bootstrap -f - >/dev/null
}

# --- 4. Root app (app of apps) ------------------------------------------------------
step_root_app() {
  log "Applying root app (env=$ENV, domain=$DOMAIN, revision=$REVISION)"
  REPO_URL="$REPO_URL" REVISION="$REVISION" VALUES_FILE="../clusters/$ENV/values.yaml" \
  DOMAIN="$DOMAIN" INGRESS_IP="$INGRESS_IP" \
    yq '.spec.source.repoURL = strenv(REPO_URL)
        | .spec.source.targetRevision = strenv(REVISION)
        | .spec.source.helm.valueFiles = [strenv(VALUES_FILE)]
        | .spec.source.helm.valuesObject.cluster.domain = strenv(DOMAIN)
        | .spec.source.helm.valuesObject.cluster.ingressIP = strenv(INGRESS_IP)' \
      "$REPO_ROOT/bootstrap/root-app.yaml" \
    | kubectl apply --server-side --force-conflicts --field-manager=kruzer-bootstrap -f - >/dev/null
}

# --- 4b. Sign-in callback (plan D3) -------------------------------------------------
# The OAuth App's callback holds the portal hostname, which contains the VM IP locally.
# GitHub has no API to change it, so when the domain changes (VM recreated with a new
# IP) say exactly what to paste. Shown once per domain; `make urls` always lists it.
step_oauth_callback() {
  [ -n "$(values_cfg '.github.oauthClientId // ""')" ] || return 0
  local callback last="$ENV_HOME/oauth-callback"
  callback="http://portal.$DOMAIN/api/auth/github/handler/frame"
  [ -f "$last" ] && [ "$(cat "$last")" = "$callback" ] && return 0
  warn "GitHub sign-in: the domain changed. Set the OAuth App's 'Authorization callback URL' to:"
  warn "  $callback"
  warn "  at https://github.com/organizations/$(values_cfg '.github.owner')/settings/applications (docs/operations.md)"
  printf '%s\n' "$callback" > "$last"
}

step_deploy_key
step_argocd
step_repo_secret
step_root_app
step_oauth_callback

# --- 5. OpenBao (only where it is the secrets backend) ---------------------------------
# Argo CD deploys it; init/unseal/config are not Kubernetes resources (plan D5).
if [ "$(values_cfg '.components.openbao.enabled')" = true ]; then
  log "Waiting for Argo CD to create OpenBao"
  for _ in $(seq 90); do kubectl -n openbao get pod openbao-0 >/dev/null 2>&1 && break; sleep 10; done
  "$REPO_ROOT/scripts/openbao-init.sh"
fi

# --- 5b. Portal's read-only Argo CD token (phase 1) -------------------------------------
# Before waiting for the apps: the backstage app's ExternalSecret needs it.
if [ "$(values_cfg '.components.backstage.enabled // false')" = true ]; then
  "$REPO_ROOT/scripts/argocd-backstage-token.sh"
fi

"$REPO_ROOT/scripts/wait-apps.sh"

# --- 7. ExternalSecrets ready ------------------------------------------------------------
# After a restart ESO may have failed while the backend was sealed and backs off before
# retrying. The environment is only "up" once every ExternalSecret has synced again.
if kubectl get crd externalsecrets.external-secrets.io >/dev/null 2>&1; then
  log "Waiting for every ExternalSecret to be synced"
  es_pending() {
    kubectl get externalsecrets -A -o json | jq -r '.items[]
      | select(any(.status.conditions[]?; .type == "Ready" and .status == "True") | not)
      | "\(.metadata.namespace)/\(.metadata.name)"'
  }
  for _ in $(seq 60); do [ -z "$(es_pending)" ] && break; sleep 5; done
  [ -z "$(es_pending)" ] || die "ExternalSecrets not synced after 5 min: $(es_pending | tr '\n' ' ')"
  log "All ExternalSecrets synced"
fi
