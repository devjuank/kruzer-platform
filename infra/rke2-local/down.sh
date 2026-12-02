#!/usr/bin/env bash
# Infra layer, provider "rke2-local": destroys the VM and the local material that
# only made sense for that cluster. The deploy key (~/.kruzer/deploy-key) is kept:
# it is still registered on GitHub and is reused by the next cluster. So are the
# provided values (~/.kruzer/secrets/): make up re-seeds them into the new OpenBao.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/../../scripts/lib.sh"
require_tools multipass

VM_NAME="${VM_NAME:-$(infra_cfg '.vm.name')}"

if multipass info "$VM_NAME" >/dev/null 2>&1; then
  log "Deleting VM '$VM_NAME'"
  multipass delete --purge "$VM_NAME"
else
  log "VM '$VM_NAME' does not exist"
fi

# Cluster-bound material: useless without the cluster (OpenBao init keys included).
for f in "$KUBECONFIG_FILE" "$CLUSTER_FILE" "$ENV_HOME/openbao-init.json"; do
  [ -e "$f" ] && rm -f "$f" && log "Removed $f"
done
log "Done. Kept: $KRUZER_HOME/deploy-key and $KRUZER_HOME/secrets/"
