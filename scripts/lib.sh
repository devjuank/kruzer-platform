#!/usr/bin/env bash
# Shared helpers for every script. Source it; do not run it.
# Rule: never print secret values (keys, tokens, passwords) from any script.
# shellcheck disable=SC2034  # variables are used by the scripts that source this file

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV="${ENV:-local}"
CLUSTER_DIR="$REPO_ROOT/clusters/$ENV"
INFRA_CONFIG="$CLUSTER_DIR/infra.yaml"
PLATFORM_VALUES="$CLUSTER_DIR/values.yaml"

# Sensitive local material lives outside the repo (CLAUDE.md, security rule 7).
KRUZER_HOME="${KRUZER_HOME:-$HOME/.kruzer}"
ENV_HOME="$KRUZER_HOME/$ENV"
KUBECONFIG_FILE="$ENV_HOME/kubeconfig"
CLUSTER_FILE="$ENV_HOME/cluster.yaml"   # infra → platform contract (plan §1)

log()  { printf '\033[36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33m!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31m✘\033[0m %s\n' "$*" >&2; exit 1; }

require_env() {
  [ -d "$CLUSTER_DIR" ] || die "environment '$ENV' not found (expected $CLUSTER_DIR)"
}

# Read a key from the infra or platform config of the current environment.
infra_cfg()  { require_env; yq -e "$1" "$INFRA_CONFIG"; }
values_cfg() { require_env; yq -e "$1" "$PLATFORM_VALUES"; }

# URL and slug of this repo, derived from github.owner + repo.name (the owner is written
# only in clusters/<env>/values.yaml). Optional argument: another values file.
platform_repo_url() {
  require_env
  yq -e '"git@github.com:" + .github.owner + "/" + .repo.name + ".git"' "${1:-$PLATFORM_VALUES}"
}
platform_repo_slug() { require_env; yq -e '.github.owner + "/" + .repo.name' "${1:-$PLATFORM_VALUES}"; }

# Read a key from the infra contract written by the infra layer.
cluster_cfg() {
  [ -f "$CLUSTER_FILE" ] || die "no cluster contract at $CLUSTER_FILE: run 'make infra-up ENV=$ENV' first"
  yq -e "$1" "$CLUSTER_FILE"
}

# Private directory (700) for sensitive local material.
ensure_private_dir() { mkdir -p "$1"; chmod 700 "$1"; }

# --- OpenBao (the local secrets backend) ------------------------------------------
OPENBAO_NS=openbao
OPENBAO_POD=openbao-0
OPENBAO_INIT_FILE="$ENV_HOME/openbao-init.json"

# Runs a shell command in the OpenBao pod as root. The root token goes through stdin
# (first line), never on a command line; whatever the caller pipes in follows it.
bao_root() {
  { jq -r '.root_token' "$OPENBAO_INIT_FILE"; cat; } |
    kubectl -n "$OPENBAO_NS" exec -i "$OPENBAO_POD" -- sh -c "read -r BAO_TOKEN; export BAO_TOKEN; $1"
}
bao_path_exists() { bao_root "bao kv metadata get -mount=secret $1" </dev/null >/dev/null 2>&1; }

# --- Values Juank provides (plan §7) ------------------------------------------------
# One line per value: <name> <OpenBao path[,path...]> <key>. Loaded with
# `make secret-load NAME=<name>`, kept outside the repo in ~/.kruzer/secrets/<name> (600)
# so `make up` re-seeds them when OpenBao is recreated. Identifiers that are not secret
# (App ID, installation ID, OAuth client ID) live in clusters/<env>/values.yaml.
SECRETS_DIR="$KRUZER_HOME/secrets"
PROVIDED_SECRETS="github-app-key platform/backstage/github-app,platform/argocd/github-app private-key
github-oauth-client-secret platform/backstage/github-oauth client-secret
ghcr-pull-token platform/registry/ghcr-pull,services/shared/ghcr-pull token"

provided_secret() { awk -v n="$1" '$1 == n' <<<"$PROVIDED_SECRETS" | grep .; }
provided_secret_names() { awk '{print $1}' <<<"$PROVIDED_SECRETS" | tr '\n' ' '; }

# Writes the local copy of a provided value to every OpenBao path of that name.
# The value goes from the file through stdin into the pod; it is never printed.
openbao_put_provided() {
  local name=$1 line paths key path
  line="$(provided_secret "$name")" || die "unknown secret name '$name'"
  read -r _ paths key <<<"$line"
  [ -s "$SECRETS_DIR/$name" ] || die "no local copy at $SECRETS_DIR/$name"
  for path in ${paths//,/ }; do
    bao_root "bao kv put -mount=secret $path $key=- >/dev/null" < "$SECRETS_DIR/$name"
  done
}

require_tools() {
  local missing=() t
  for t in "$@"; do command -v "$t" >/dev/null 2>&1 || missing+=("$t"); done
  [ ${#missing[@]} -eq 0 ] || die "missing tools: ${missing[*]} (see README → Requirements)"
}
