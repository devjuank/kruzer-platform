#!/usr/bin/env bash
# Loads a value Juank provides into OpenBao without it passing through Git, a chat or the
# terminal output (plan §7, docs/secrets.md). Only the names listed in PROVIDED_SECRETS
# (scripts/lib.sh) are accepted, and each one goes to its fixed path(s).
#   - the value comes from FILE, or from a hidden prompt, or from stdin (when piped);
#   - a copy is kept in ~/.kruzer/secrets/<name> (600), outside the repo, so `make up`
#     re-seeds it when OpenBao is recreated (make down keeps that folder);
#   - it never prints the value.
# Usage: secret-load.sh <name> [file]
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq

NAME="${1:-}"
FILE="${2:-}"
[ -n "$NAME" ] || die "usage: make secret-load NAME=<name> [FILE=<path>]   (names: $(provided_secret_names))"
provided_secret "$NAME" >/dev/null || die "unknown NAME '$NAME' (names: $(provided_secret_names))"

export KUBECONFIG="$KUBECONFIG_FILE"
[ -f "$KUBECONFIG" ] || die "no kubeconfig at $KUBECONFIG: run 'make up' first"
[ -f "$OPENBAO_INIT_FILE" ] || die "OpenBao is not initialized ($OPENBAO_INIT_FILE missing): run 'make up' first"

ensure_private_dir "$KRUZER_HOME"
ensure_private_dir "$SECRETS_DIR"
dest="$SECRETS_DIR/$NAME"
tmp="$(umask 077; mktemp "$SECRETS_DIR/.$NAME.XXXXXX")"
trap 'rm -f "$tmp"' EXIT

if [ -n "$FILE" ]; then
  [ -f "$FILE" ] || die "file not found: $FILE"
  cat "$FILE" > "$tmp"
elif [ -t 0 ]; then
  printf 'Value for %s (input is hidden, Enter to finish): ' "$NAME" >&2
  IFS= read -rs value
  printf '\n' >&2
  printf '%s' "$value" > "$tmp"
  unset value
else
  cat > "$tmp"
fi
[ -s "$tmp" ] || die "empty value: nothing loaded"

mv "$tmp" "$dest"
chmod 600 "$dest"
openbao_put_provided "$NAME"

read -r _ paths _ <<<"$(provided_secret "$NAME")"
log "Loaded $NAME into OpenBao (${paths//,/, }); local copy: $dest (600). The value was not shown."
[ -n "$FILE" ] && [ "$FILE" != "$dest" ] && warn "You can delete $FILE now: the copy in $SECRETS_DIR is the one make up uses."
exit 0
