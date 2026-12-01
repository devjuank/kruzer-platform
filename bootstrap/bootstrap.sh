#!/usr/bin/env bash
# Platform layer bootstrap (plan §6). Provider-agnostic: it only reads the infra
# contract (~/.kruzer/<env>/kubeconfig + cluster.yaml) and clusters/<env>/values.yaml.
# Steps (each idempotent):
#   1. deploy key  → read-only SSH key for Argo CD, registered on GitHub
# Never prints private keys, tokens or passwords.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/../scripts/lib.sh"
require_tools ssh-keygen git yq

REPO_URL="$(values_cfg '.repo.url')"
# git@github.com:<owner>/<repo>.git → <owner>/<repo>
REPO_SLUG="$(sed -E 's#^git@github\.com:##; s#\.git$##' <<<"$REPO_URL")"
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

step_deploy_key
