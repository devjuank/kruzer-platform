#!/usr/bin/env bash
# Infra layer, provider "rke2-local": creates or starts a Multipass VM with RKE2 and
# writes the contract for the platform layer (plan §1):
#   ~/.kruzer/<env>/kubeconfig    admin kubeconfig pointing at the VM IP (600)
#   ~/.kruzer/<env>/cluster.yaml  non-sensitive cluster facts (domain, ingressIP)
# Idempotent: running it again on a healthy VM changes nothing.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/../../scripts/lib.sh"
require_tools multipass jq yq kubectl

# Config from clusters/<env>/infra.yaml; env vars override it for one run.
VM_NAME="${VM_NAME:-$(infra_cfg '.vm.name')}"
VM_IMAGE="${VM_IMAGE:-$(infra_cfg '.vm.image')}"
VM_CPUS="${VM_CPUS:-$(infra_cfg '.vm.cpus')}"
VM_MEMORY="${VM_MEMORY:-$(infra_cfg '.vm.memory')}"
VM_DISK="${VM_DISK:-$(infra_cfg '.vm.disk')}"
RKE2_VERSION="$(infra_cfg '.rke2.version')"
RKE2_CNI="$(infra_cfg '.rke2.cni')"

vm_state() {
  multipass info "$VM_NAME" --format json 2>/dev/null | jq -r --arg n "$VM_NAME" '.info[$n].state' || echo Absent
}
vm_ip() {
  multipass info "$VM_NAME" --format json | jq -r --arg n "$VM_NAME" '.info[$n].ipv4[0] // empty'
}

state="$(vm_state)"
case "$state" in
  Absent)
    log "Creating VM '$VM_NAME' (${VM_CPUS} CPU, ${VM_MEMORY} RAM, ${VM_DISK} disk) with RKE2 $RKE2_VERSION ($RKE2_CNI)"
    rendered="$(mktemp "${TMPDIR:-/tmp}/kruzer-cloud-init.XXXXXX")"
    trap 'rm -f "$rendered"' EXIT
    sed -e "s|__RKE2_VERSION__|$RKE2_VERSION|g" -e "s|__CNI__|$RKE2_CNI|g" -e "s|__VM_NAME__|$VM_NAME|g" \
      "$(dirname "$0")/cloud-init.yaml" > "$rendered"
    multipass launch "$VM_IMAGE" --name "$VM_NAME" --cpus "$VM_CPUS" --memory "$VM_MEMORY" \
      --disk "$VM_DISK" --timeout 1200 --cloud-init "$rendered"
    ;;
  Stopped|Suspended)
    log "Starting VM '$VM_NAME' ($state)"
    multipass start "$VM_NAME"
    ;;
  Running)
    log "VM '$VM_NAME' already running"
    ;;
  *)
    die "VM '$VM_NAME' is in state '$state': fix it with multipass or run 'make infra-down ENV=$ENV'"
    ;;
esac

ip="$(vm_ip)"
[ -n "$ip" ] || die "VM '$VM_NAME' has no IPv4 address"

# Wait for rke2-server to write its kubeconfig (first boot or after a restart).
for _ in $(seq 60); do
  multipass exec "$VM_NAME" -- sudo test -f /etc/rancher/rke2/rke2.yaml && break
  sleep 5
done
multipass exec "$VM_NAME" -- sudo test -f /etc/rancher/rke2/rke2.yaml || die "RKE2 did not start (see: multipass exec $VM_NAME -- sudo journalctl -u rke2-server)"

installed="$(multipass exec "$VM_NAME" -- /var/lib/rancher/rke2/bin/kubectl version --client -o json 2>/dev/null | jq -r '.clientVersion.gitVersion' || true)"
case "$RKE2_VERSION" in
  "${installed}"*) ;;
  *) warn "VM runs ${installed:-unknown}, config says $RKE2_VERSION: upgrades are not automatic (make infra-down && make infra-up)" ;;
esac

# Contract, part 1: kubeconfig (private, written atomically, never printed).
ensure_private_dir "$KRUZER_HOME"
ensure_private_dir "$ENV_HOME"
tmp_kc="$(mktemp "$ENV_HOME/kubeconfig.XXXXXX")"
multipass exec "$VM_NAME" -- sudo cat /etc/rancher/rke2/rke2.yaml \
  | sed "s|https://127.0.0.1:6443|https://$ip:6443|" \
  | yq '(.clusters[].name, .users[].name, .contexts[].name) = "kruzer-'"$ENV"'"
        | .contexts[].context.cluster = "kruzer-'"$ENV"'"
        | .contexts[].context.user = "kruzer-'"$ENV"'"
        | .current-context = "kruzer-'"$ENV"'"' > "$tmp_kc"
chmod 600 "$tmp_kc"
# Only replace it when it changed (idempotent: a re-run leaves files untouched).
if cmp -s "$tmp_kc" "$KUBECONFIG_FILE"; then rm -f "$tmp_kc"; else mv "$tmp_kc" "$KUBECONFIG_FILE"; fi

# Wait until the node is Ready and RKE2's own components (CNI, CoreDNS, ...) are up.
log "Waiting for the node and the system components"
k() { kubectl --kubeconfig "$KUBECONFIG_FILE" "$@"; }
# After a restart the kubeconfig already exists but the API server takes a while to answer.
for _ in $(seq 120); do k get --raw /readyz >/dev/null 2>&1 && break; sleep 5; done
k get --raw /readyz >/dev/null 2>&1 || die "Kubernetes API not ready after 10 min (see: multipass exec $VM_NAME -- sudo journalctl -u rke2-server)"
k wait node --all --for=condition=Ready --timeout=600s >/dev/null
system_ready() {
  # Every helm-install job of RKE2 succeeded (they retry on their own)...
  local jobs pending
  jobs="$(k -n kube-system get jobs -o json)" || return 1
  [ "$(jq '.items | length' <<<"$jobs")" -gt 0 ] || return 1
  [ "$(jq '[.items[] | select((.status.succeeded // 0) < 1)] | length' <<<"$jobs")" -eq 0 ] || return 1
  # ...and every non-job pod is Running with all containers ready.
  pending="$(k -n kube-system get pods -o json | jq '[.items[]
      | select(.metadata.ownerReferences[0].kind != "Job")
      | select(.status.phase != "Running" or any(.status.containerStatuses[]?; .ready | not))] | length')"
  [ "$pending" -eq 0 ]
}
for _ in $(seq 120); do system_ready && break; sleep 5; done
system_ready || die "system components not ready after 10 min (see: make status ENV=$ENV)"

# Contract, part 2: non-sensitive cluster facts for the platform layer.
contract="# Written by infra/rke2-local/up.sh. Do not edit: it is regenerated on every run.
provider: rke2-local
env: $ENV
domain: $ip.nip.io
ingressIP: $ip"
# Only rewrite it when it changed (e.g. the VM got a new IP).
[ "$(cat "$CLUSTER_FILE" 2>/dev/null)" = "$contract" ] || printf '%s\n' "$contract" > "$CLUSTER_FILE"

log "Cluster ready: $VM_NAME ($ip)"
echo "    kubeconfig: $KUBECONFIG_FILE"
echo "    contract:   $CLUSTER_FILE"
echo "    use it:     export KUBECONFIG=$KUBECONFIG_FILE"
