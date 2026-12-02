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

require_tools() {
  local missing=() t
  for t in "$@"; do command -v "$t" >/dev/null 2>&1 || missing+=("$t"); done
  [ ${#missing[@]} -eq 0 ] || die "missing tools: ${missing[*]} (see README → Requirements)"
}
