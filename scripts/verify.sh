#!/usr/bin/env bash
# Acceptance checks of the running environment (plan §12). Run with `make verify`.
# Grows task by task: every task that touches the cluster adds its checks here.
# Prints ✔/✘ per check and exits non-zero if any check fails. Never prints secrets.
#
# Spec acceptance criteria (specs/phase-0/spec.md) → where they are checked:
#   1  make up from a clean machine        → process test (T19: make down && make up, then this script)
#   2  make down destroys, make up recreates → process test (T19)
#   3  make up is idempotent                → process test (T16: state snapshot before/after a second run)
#   4  every app Synced and Healthy         → "GitOps"
#   5  Argo CD manages itself               → "GitOps" (owns its resources, automated sync); live change tested in T7
#   6  a Git change reaches the cluster     → "GitOps" (automated sync + self-heal on every app),
#                                             "Observability" (Grafana runs the value in Git); live change tested in T15
#   7  External Secrets example works       → "External Secrets end to end"
#   8  Grafana via ingress, login, data     → "Observability"
#   9  gitleaks clean, CI green             → "Repository and security"
#   10 no sensitive value in the repo       → "Repository and security"
#   11 every version pinned                 → "Repository and security" (running images) + make lint (sources)
#   12 README is enough                     → process test (T19)
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools kubectl jq yq curl
set +e   # a failing check must not stop the others

export KUBECONFIG="$KUBECONFIG_FILE"
PROVIDER="$(cluster_cfg '.provider')"
DOMAIN="$(cluster_cfg '.domain')"
INGRESS_IP="$(cluster_cfg '.ingressIP // ""')"
REPO_SLUG="$(platform_repo_slug)"
REVISION="$(values_cfg '.repo.revision')"

failed=0
pass() { printf '  \033[32m✔\033[0m %s\n' "$1"; }
fail() { printf '  \033[31m✘\033[0m %s\n' "$1"; failed=1; }
warn_check() { printf '  \033[33m!\033[0m %s\n' "$1"; }

# check <description> <function> [tries]: retries every 5s. The function's output is
# discarded, so check functions use plain grep, never grep -q: with pipefail, grep -q
# exiting early can SIGPIPE the command before it and fail the check at random.
check() {
  local desc=$1 fn=$2 tries=${3:-1} i
  for ((i = 1; i <= tries; i++)); do
    if "$fn" >/dev/null 2>&1; then pass "$desc"; return; fi
    ((i < tries)) && sleep 5
  done
  fail "$desc"
}

# GET http://<name>.<domain><path>; prints the status code. When the environment
# has an ingress IP, --resolve skips DNS so a local DNS problem can't hide the
# cluster's real state (DNS is checked separately).
http_code() {
  local name=$1 path=$2 resolve=()
  [ -n "$INGRESS_IP" ] && resolve=(--resolve "$name.$DOMAIN:80:$INGRESS_IP")
  curl -s -o /dev/null -w '%{http_code}' --max-time 5 ${resolve[@]+"${resolve[@]}"} "http://$name.$DOMAIN$path"
}

app_status() { kubectl -n argocd get application "$1" -o jsonpath='{.status.sync.status}/{.status.health.status}'; }
file_mode()  { stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1"; }   # octal permissions (macOS or GNU stat)

# --- Infra contract (T5) ------------------------------------------------------
contract_files()  { [ "$(stat -f '%Lp' "$KUBECONFIG_FILE" 2>/dev/null || stat -c '%a' "$KUBECONFIG_FILE")" = 600 ] && [ -f "$CLUSTER_FILE" ]; }
api_ready()       { kubectl get --raw /readyz; }
nodes_ready()     { ! kubectl get nodes --no-headers | awk '{print $2}' | grep -v '^Ready$'; }
k8s_minor()       { kubectl version -o json | jq -e '.serverVersion.minor | startswith("36")'; }
cilium_ready()    { kubectl -n kube-system rollout status ds/cilium --timeout=5s; }
no_rke2_traefik() { ! kubectl -n kube-system get deploy,ds -o name | grep 'rke2-traefik'; }
system_pods_ok()  { [ -z "$(kubectl get pods -A --no-headers --field-selector=status.phase!=Running,status.phase!=Succeeded)" ]; }

echo "Infra ($PROVIDER, env=$ENV)"
check "contract present (kubeconfig 600 + cluster.yaml)" contract_files
check "Kubernetes API ready" api_ready
check "all nodes Ready" nodes_ready
check "Kubernetes 1.36 (supported by EKS)" k8s_minor
check "CNI Cilium running" cilium_ready
if [ "$PROVIDER" = rke2-local ]; then
  check "RKE2's bundled Traefik is disabled" no_rke2_traefik
fi
check "all pods Running or Completed" system_pods_ok 24   # tolerates a rollout in progress

# --- GitOps: Argo CD (T6, T7) -----------------------------------------------------
deploy_key_ro()   { gh api "repos/$REPO_SLUG/keys" --jq ".[] | select(.key == \"$(cut -d' ' -f1,2 "$KRUZER_HOME/deploy-key.pub")\") | .read_only" | grep -x true; }
repo_secret()     { kubectl -n argocd get secret repo-kruzer-platform -o jsonpath='{.metadata.labels.argocd\.argoproj\.io/secret-type}' | grep -x repository; }
repo_connected()  { kubectl -n argocd get application root -o jsonpath='{.status.sync.revision}' | grep -E '^[0-9a-f]{40}$'; }
root_at_head()    {
  local head
  head="$(git -C "$REPO_ROOT" ls-remote origin "refs/heads/$REVISION" | cut -f1)"
  [ -n "$head" ] && [ "$(kubectl -n argocd get application root -o jsonpath='{.status.sync.revision}')" = "$head" ]
}
all_apps_ok()     {
  local s
  s="$(kubectl -n argocd get applications -o json | jq -r '.items[] | "\(.status.sync.status)/\(.status.health.status)"')"
  [ -n "$s" ] && ! grep -qv '^Synced/Healthy$' <<<"$s"
}
argocd_self()     {
  [ "$(app_status argocd)" = Synced/Healthy ] &&
  kubectl -n argocd get deploy argocd-server -o jsonpath='{.metadata.annotations.argocd\.argoproj\.io/tracking-id}' | grep '^argocd:'
}

echo "GitOps (Argo CD)"
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  check "deploy key registered on GitHub, read-only" deploy_key_ro
else
  warn_check "deploy key on GitHub not checked (gh not authenticated)"
fi
check "repository secret present" repo_secret
check "Argo CD reads the repo" repo_connected
# Argo CD polls Git every ~2 min plus up to 1 min of jitter: allow 5 min after a push.
check "root app is at the latest commit of $REVISION" root_at_head 60
# Retries: right after a change to platform/argocd/values.yaml, Argo CD is syncing itself.
check "Argo CD manages itself (argocd app owns its resources)" argocd_self 24
check "every Application Synced and Healthy" all_apps_ok 36
# Criteria 5 and 6 rely on this: Git changes are applied and drift is reverted without commands.
apps_automated() {
  kubectl -n argocd get applications -o json | jq -e '[.items[]
    | select(.spec.syncPolicy.automated.prune != true or .spec.syncPolicy.automated.selfHeal != true)] | length == 0'
}
check "every Application syncs automatically (prune + self-heal)" apps_automated

# --- Ingress (T8) ----------------------------------------------------------------
ingress_address() {
  local want=${INGRESS_IP:-.} addrs
  addrs="$(kubectl get ingress -A -o json | jq -r '.items[] | (.status.loadBalancer.ingress // [] | map(.ip // .hostname) | join(","))')"
  [ -n "$addrs" ] && ! grep -qvE "$want" <<<"$addrs"
}
argocd_ui()     { [ "$(http_code argocd /)" = 200 ]; }
traefik_ready() { kubectl -n traefik rollout status deploy/traefik --timeout=5s; }
default_class() { kubectl get ingressclass traefik -o jsonpath='{.metadata.annotations.ingressclass\.kubernetes\.io/is-default-class}' | grep -x true; }

echo "Ingress (Traefik)"
check "Traefik running" traefik_ready
check "IngressClass traefik is the default" default_class
check "every Ingress has an address${INGRESS_IP:+ ($INGRESS_IP)}" ingress_address 12
check "Argo CD UI → 200 (http://argocd.$DOMAIN/)" argocd_ui 6

# --- Storage (T9) -----------------------------------------------------------------
default_sc_count() { kubectl get storageclass -o json | jq '[.items[] | select(.metadata.annotations["storageclass.kubernetes.io/is-default-class"] == "true")] | length'; }
one_default_sc()   { [ "$(default_sc_count)" = 1 ]; }
local_path_default() {
  kubectl get storageclass local-path -o jsonpath='{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}' | grep -x true
}

echo "Storage"
check "exactly one default StorageClass" one_default_sc
if [ "$(values_cfg '.components.localPath.enabled')" = true ]; then
  check "local-path is the default StorageClass" local_path_default
fi

# --- Secrets backend: OpenBao (T10, T11) -------------------------------------------
if [ "$(values_cfg '.components.openbao.enabled')" = true ]; then
  # bao status exits 2 while sealed; the JSON is still valid.
  bao_status()   { kubectl -n openbao exec openbao-0 -- bao status -format=json 2>/dev/null || true; }
  bao_pvc()      { [ "$(kubectl -n openbao get pvc data-openbao-0 -o jsonpath='{.status.phase}')" = Bound ]; }
  bao_running()  { [ "$(kubectl -n openbao get pod openbao-0 -o jsonpath='{.status.phase}')" = Running ]; }
  bao_storage()  { bao_status | jq -e '.storage_type == "pebbledb"'; }

  init_file="$ENV_HOME/openbao-init.json"
  bao_init_file() { [ -f "$init_file" ] && [ "$(file_mode "$init_file")" = 600 ]; }
  bao_unsealed()  { bao_status | jq -e '.initialized == true and .sealed == false'; }
  bao_ui()        { [ "$(http_code bao /ui/)" = 200 ]; }
  # Configuration, read with the root token passed through stdin (never printed).
  bao_root_q()    { { jq -r '.root_token' "$init_file"; } | kubectl -n openbao exec -i openbao-0 -- sh -c "read -r BAO_TOKEN; export BAO_TOKEN; $1"; }
  bao_kv2()       { bao_root_q 'bao secrets list -format=json' | jq -e '."secret/".options.version == "2"'; }
  bao_k8s_auth()  { bao_root_q 'bao auth list -format=json' | jq -e 'has("kubernetes/")'; }
  bao_policy()    { bao_root_q 'bao policy read external-secrets' | grep 'secret/data/platform/\*'; }
  bao_role()      { bao_root_q 'bao read -format=json auth/kubernetes/role/external-secrets' | jq -e '.data.policies | index("external-secrets")'; }
  bao_seeded()    { bao_root_q 'bao kv metadata get -mount=secret platform/monitoring/grafana-admin' && bao_root_q 'bao kv metadata get -mount=secret platform/demo/example'; }

  echo "Secrets backend (OpenBao)"
  check "data volume Bound (local-path provisions)" bao_pvc
  check "openbao-0 Running" bao_running 6
  check "persistent storage, not dev mode (pebbledb)" bao_storage
  check "init material in $init_file (600)" bao_init_file
  check "initialized and unsealed" bao_unsealed 6
  check "UI → 200 (http://bao.$DOMAIN/ui/)" bao_ui 6
  check "KV v2 mounted at secret/" bao_kv2
  check "Kubernetes auth enabled" bao_k8s_auth
  check "policy external-secrets (read-only on platform/*) loaded from Git" bao_policy
  check "role external-secrets bound to the policy" bao_role
  check "seed paths exist (values not shown)" bao_seeded
fi

# --- External Secrets Operator (T12) ----------------------------------------------
if [ "$(values_cfg '.components.externalSecrets.enabled')" = true ]; then
  eso_crds()     { for c in externalsecrets clustersecretstores secretstores; do kubectl get crd "$c.external-secrets.io" || return 1; done; }
  eso_ready()    { for d in external-secrets external-secrets-webhook external-secrets-cert-controller; do kubectl -n external-secrets rollout status "deploy/$d" --timeout=5s || return 1; done; }
  eso_sa()       { kubectl -n external-secrets get serviceaccount external-secrets; }
  eso_webhook()  { kubectl get validatingwebhookconfiguration -o json | jq -e '[.items[] | select(.metadata.name | test("externalsecret|secretstore")) | .webhooks[].clientConfig.caBundle // empty] | length > 0'; }
  eso_app_ok()   { [ "$(app_status external-secrets)" = Synced/Healthy ]; }

  echo "External Secrets Operator"
  check "CRDs installed (ExternalSecret, ClusterSecretStore, SecretStore)" eso_crds
  check "controller, webhook and cert-controller ready" eso_ready 6
  check "service account external-secrets/external-secrets (bound in OpenBao)" eso_sa
  check "webhook CA injected by the cert-controller" eso_webhook 6
  check "app Synced and Healthy (CA injection is not drift)" eso_app_ok 12
fi

# --- CloudNativePG operator (phase 1, T5) ------------------------------------------
if [ "$(values_cfg '.components.cloudnativePg.enabled')" = true ]; then
  cnpg_crds()   { for c in clusters poolers backups scheduledbackups; do kubectl get crd "$c.postgresql.cnpg.io" || return 1; done; }
  cnpg_ready()  { kubectl -n cnpg-system rollout status deploy/cnpg-cloudnative-pg --timeout=5s; }
  cnpg_webhook() { kubectl get mutatingwebhookconfiguration cnpg-mutating-webhook-configuration -o json | jq -e '[.webhooks[].clientConfig.caBundle // empty] | length > 0'; }
  cnpg_app_ok() { [ "$(app_status cloudnative-pg)" = Synced/Healthy ]; }

  echo "CloudNativePG operator"
  check "CRDs installed (Cluster, Pooler, Backup, ScheduledBackup)" cnpg_crds
  check "operator ready" cnpg_ready 12
  check "webhook CA injected by the operator" cnpg_webhook 6
  check "app Synced and Healthy (CA injection is not drift)" cnpg_app_ok 12
fi

# --- ClusterSecretStore (T13) -----------------------------------------------------
if [ "$(values_cfg '.components.secretStores.enabled')" = true ]; then
  backend="$(values_cfg '.components.secretStores.backend')"
  store_ready()   { kubectl get clustersecretstore "$1" -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"'; }
  platform_ready() { store_ready platform-secrets; }
  services_ready() { store_ready service-secrets; }
  store_backend() { [ "$(kubectl get clustersecretstores -o json | jq -r --arg b "$backend" '[.items[] | select(.metadata.labels["kruzer.io/secrets-backend"] == $b)] | length')" = 2 ]; }
  only_stores()   { [ "$(kubectl get clustersecretstores -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | sort | tr '\n' ' ')" = "platform-secrets service-secrets " ]; }

  # Isolation (D7): a throwaway namespace labelled as a service may use service-secrets
  # but not platform-secrets. Both directions are tested for real:
  #   - allowed: a throwaway value at services/verify/example must reach a Secret there;
  #   - denied: no Secret from platform-secrets, and ESO logs that the store's namespace
  #     condition rejected it (the ExternalSecret status only says "could not get secret
  #     data from provider", so the status alone cannot tell this apart from other errors).
  # The namespace and the throwaway value are deleted afterwards.
  ISO_NS=kruzer-verify-isolation
  ISO_PATH=services/verify/example
  iso_value_put() {
    [ "$(values_cfg '.components.openbao.enabled')" = true ] || return 0
    printf 'verify-%s' "$(openssl rand -hex 4)" | bao_root "bao kv put -mount=secret $ISO_PATH message=- >/dev/null"
  }
  iso_value_delete() {
    [ "$(values_cfg '.components.openbao.enabled')" = true ] || return 0
    bao_root "bao kv metadata delete -mount=secret $ISO_PATH" </dev/null >/dev/null 2>&1 || true
  }
  iso_setup() {
    iso_value_put
    kubectl create namespace "$ISO_NS" --dry-run=client -o yaml \
      | kubectl label --local -f - kruzer.io/service=verify -o yaml | kubectl apply -f - >/dev/null
    for store in platform-secrets service-secrets; do
      kubectl apply -f - >/dev/null <<EOF
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: { name: via-$store, namespace: $ISO_NS }
spec:
  refreshInterval: 1h
  secretStoreRef: { kind: ClusterSecretStore, name: $store }
  target: { name: via-$store }
  data:
    - secretKey: value
      remoteRef: { key: $( [ "$store" = platform-secrets ] && echo platform/demo/example || echo "$ISO_PATH" ), property: message }
EOF
    done
  }
  es_not_ready() { kubectl -n "$ISO_NS" get externalsecret "via-$1" -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "False"'; }
  iso_platform_denied() {
    es_not_ready platform-secrets || return 1
    ! kubectl -n "$ISO_NS" get secret via-platform-secrets >/dev/null 2>&1 || return 1
    kubectl -n external-secrets logs deploy/external-secrets --since=5m \
      | grep 'platform-secrets' | grep 'not allowed from namespace' | grep "$ISO_NS" >/dev/null
  }
  iso_services_allowed() { [ -n "$(kubectl -n "$ISO_NS" get secret via-service-secrets -o jsonpath='{.data.value}')" ]; }

  echo "ClusterSecretStores (platform-secrets, service-secrets)"
  check "platform-secrets Ready (ESO authenticates to $backend)" platform_ready 12
  check "service-secrets Ready (ESO authenticates to $backend)" services_ready 12
  check "both use the env backend ($backend)" store_backend
  check "they are the only ClusterSecretStores (ExternalSecrets never name a backend)" only_stores
  iso_setup
  check "a service namespace can use service-secrets (a value at $ISO_PATH reaches a Secret)" iso_services_allowed 24
  check "a service namespace cannot use platform-secrets (no Secret; ESO: denied by the store's condition)" iso_platform_denied 12
  kubectl delete namespace "$ISO_NS" --wait=false >/dev/null 2>&1 || true
  iso_value_delete
fi

# --- Image pull secret ghcr-pull (phase 1, T7; plan D6, D7) ---------------------------
# Two throwaway namespaces labelled registry-pull=true, one of them also a service: each
# must get ghcr-pull through its own store, and GHCR must accept the credential inside.
# The token goes from the Secret to curl through stdin (-K -): never printed.
if [ "$(values_cfg '.components.registryPull.enabled')" = true ]; then
  RP_PLATFORM=kruzer-verify-pull-platform
  RP_SERVICE=kruzer-verify-pull-service
  REGISTRY="$(values_cfg '.registry')"
  rp_setup() {
    kubectl create namespace "$RP_PLATFORM" --dry-run=client -o yaml \
      | kubectl label --local -f - kruzer.io/registry-pull=true -o yaml | kubectl apply -f - >/dev/null
    kubectl create namespace "$RP_SERVICE" --dry-run=client -o yaml \
      | kubectl label --local -f - kruzer.io/registry-pull=true kruzer.io/service=verify -o yaml | kubectl apply -f - >/dev/null
  }
  ces_ready() {
    for c in ghcr-pull-platform ghcr-pull-services; do
      kubectl get clusterexternalsecret "$c" -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"' || return 1
    done
  }
  pull_secret_type() { [ "$(kubectl -n "$1" get secret ghcr-pull -o jsonpath='{.type}')" = kubernetes.io/dockerconfigjson ]; }
  pull_secret_works() {
    local pw
    pw="$(kubectl -n "$1" get secret ghcr-pull -o json | jq -r '.data[".dockerconfigjson"]' | base64 -d | jq -r --arg r "$REGISTRY" '.auths[$r].password')"
    [ -n "$pw" ] || return 1
    printf 'user = "kruzer:%s"\n' "$pw" \
      | curl -sf --max-time 10 -K - "https://$REGISTRY/token?service=$REGISTRY&scope=repository:$REPO_SLUG:pull" | jq -e '.token | length > 0'
  }
  rp_platform_type() { pull_secret_type "$RP_PLATFORM"; }
  rp_service_type()  { pull_secret_type "$RP_SERVICE"; }
  rp_platform_ok()   { pull_secret_works "$RP_PLATFORM"; }
  rp_service_ok()    { pull_secret_works "$RP_SERVICE"; }

  echo "Image pull secret ghcr-pull"
  check "ClusterExternalSecrets ghcr-pull-platform and ghcr-pull-services Ready" ces_ready 12
  rp_setup
  check "a platform namespace gets ghcr-pull (dockerconfigjson, through platform-secrets)" rp_platform_type 24
  check "a service namespace gets ghcr-pull (dockerconfigjson, through service-secrets)" rp_service_type 24
  check "$REGISTRY accepts the credential from the platform namespace" rp_platform_ok 6
  check "$REGISTRY accepts the credential from the service namespace too" rp_service_ok 6
  kubectl delete namespace "$RP_PLATFORM" "$RP_SERVICE" --wait=false >/dev/null 2>&1 || true
fi

# --- The portal: Backstage + its Postgres (phase 1, T10 and T12; criterion 11) --------
if [ "$(values_cfg '.components.backstage.enabled // false')" = true ]; then
  BS_NS=backstage
  BS_IMAGE="$(values_cfg '.registry')/$(values_cfg '.github.owner')/$(values_cfg '.components.backstage.image.repository'):$(values_cfg '.components.backstage.image.tag')"
  bs_app_ok()   { [ "$(app_status backstage)" = Synced/Healthy ]; }
  bs_db_ok()    { kubectl -n "$BS_NS" get cluster portal-db -o json | jq -e '.status.phase == "Cluster in healthy state"'; }
  bs_secrets()  {
    for es in portal-db-credentials backstage-secrets; do
      kubectl -n "$BS_NS" get externalsecret "$es" -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"' || return 1
    done
  }
  bs_ready()    { kubectl -n "$BS_NS" rollout status deploy/backstage --timeout=5s; }
  bs_image()    { [ "$(kubectl -n "$BS_NS" get deploy backstage -o jsonpath='{.spec.template.spec.containers[0].image}')" = "$BS_IMAGE" ]; }
  bs_health()   { [ "$(http_code portal /healthcheck)" = 200 ]; }
  # Over plain HTTP the CSP must not ask the browser to upgrade requests to HTTPS: with
  # it, every script fails on the self-signed certificate and the page is black.
  bs_csp_http() {
    local resolve=()
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "portal.$DOMAIN:80:$INGRESS_IP")
    ! curl -sI --max-time 10 ${resolve[@]+"${resolve[@]}"} "http://portal.$DOMAIN/" | grep -i '^content-security-policy' | grep -q 'upgrade-insecure-requests'
  }
  # The read-only Argo CD token (T10): it lists applications and may not sync one.
  # It goes from the Secret into curl's config through stdin, never on a command line.
  argocd_with_token() {
    local method=$1 path=$2 resolve=()
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "argocd.$DOMAIN:80:$INGRESS_IP")
    kubectl -n "$BS_NS" get secret backstage-secrets -o jsonpath='{.data.ARGOCD_TOKEN}' | base64 -d \
      | xargs -0 printf 'header = "Authorization: Bearer %s"\n' \
      | curl -s -o /dev/null -w '%{http_code}' --max-time 10 -K - -X "$method" ${resolve[@]+"${resolve[@]}"} \
          -H 'Content-Type: application/json' ${3:+-d "$3"} "http://argocd.$DOMAIN/api/v1$path"
  }
  bs_token_reads()   { [ "$(argocd_with_token GET /applications)" = 200 ]; }
  # A well-formed sync request (JSON body, dry run), so the only possible rejection is
  # the permission one: without a body Argo CD answers 415 before checking permissions.
  bs_token_no_sync() { [ "$(argocd_with_token POST /applications/backstage/sync '{"dryRun": true}')" = 403 ]; }

  # Criterion 11: data in the portal's Postgres survives a restart of the Backstage pod.
  # A marker row is written, the pod is deleted, and the row must still be there.
  psql_portal() { kubectl -n "$BS_NS" exec portal-db-1 -c postgres -- psql -d backstage -tAc "$1"; }
  BS_MARK="verify-$(openssl rand -hex 4)"
  bs_persist() {
    psql_portal "CREATE TABLE IF NOT EXISTS kruzer_verify (id text PRIMARY KEY, at timestamptz DEFAULT now()); INSERT INTO kruzer_verify (id) VALUES ('$BS_MARK');" >/dev/null || return 1
    kubectl -n "$BS_NS" delete pod -l app.kubernetes.io/component=backstage --wait=true >/dev/null || return 1
    kubectl -n "$BS_NS" rollout status deploy/backstage --timeout=180s >/dev/null || return 1
    [ "$(psql_portal "SELECT count(*) FROM kruzer_verify WHERE id = '$BS_MARK'")" = 1 ] || return 1
    psql_portal "DELETE FROM kruzer_verify WHERE id = '$BS_MARK'" >/dev/null
  }

  # Sign-in (T16, moved from T12): GitHub with the OAuth App of the values, and the
  # callback on this environment's portal hostname (plan D3).
  bs_signin() {
    local loc resolve=() cb
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "portal.$DOMAIN:80:$INGRESS_IP")
    loc="$(curl -s -o /dev/null -w '%{redirect_url}' --max-time 10 ${resolve[@]+"${resolve[@]}"} "http://portal.$DOMAIN/api/auth/github/start?env=production")"
    cb="$(jq -rn --arg u "http://portal.$DOMAIN/api/auth/github/handler/frame" '$u|@uri')"
    [[ "$loc" == https://github.com/login/oauth/authorize?* ]] &&
      [[ "$loc" == *"client_id=$(values_cfg '.github.oauthClientId')"* ]] &&
      [[ "$loc" == *"redirect_uri=$cb"* ]]
  }
  # The portal's API with the static MCP token (plan D8), read from the Secret through
  # stdin: never printed, never on a command line.
  portal_api() {
    local resolve=()
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "portal.$DOMAIN:80:$INGRESS_IP")
    kubectl -n "$BS_NS" get secret backstage-secrets -o jsonpath='{.data.MCP_TOKEN}' | base64 -d \
      | xargs -0 printf 'header = "Authorization: Bearer %s"\n' \
      | curl -sf --max-time 60 -K - ${resolve[@]+"${resolve[@]}"} "http://portal.$DOMAIN/api$1"
  }
  bs_components() {
    local names
    names="$(portal_api '/catalog/entities/by-query?filter=kind=component' | jq -r '[.items[].metadata.name] | sort | join(" ")')"
    [[ " $names " == *" kruzer-platform "* && " $names " == *" kruzer-portal "* ]]
  }
  bs_user() { portal_api '/catalog/entities/by-name/user/default/devjuank' | jq -e '.metadata.name == "devjuank"'; }
  # TechDocs are built on demand: trigger the build, then the metadata and the site's
  # home page (index.html, where the portal opens the docs) must be served.
  bs_techdocs() {
    local c
    for c in kruzer-platform kruzer-portal; do
      portal_api "/techdocs/sync/default/component/$c" >/dev/null || true
      portal_api "/techdocs/metadata/techdocs/default/component/$c" | jq -e --arg c "$c" '.site_name == $c' || return 1
      portal_api "/techdocs/static/docs/default/component/$c/index.html" | grep -q "<title>" || return 1
    done
  }
  bs_links() {
    portal_api '/catalog/entities/by-name/component/default/kruzer-portal' \
      | jq -e --arg u "http://argocd.$DOMAIN/applications/argocd/backstage" '[.metadata.links[]?.url] | index($u) != null'
  }

  echo "Portal (Backstage)"
  check "app Synced and Healthy" bs_app_ok 24
  check "Postgres portal-db healthy (CloudNativePG)" bs_db_ok 24
  check "secrets synced from the backend (portal-db-credentials, backstage-secrets)" bs_secrets 12
  check "Backstage ready" bs_ready 24
  check "runs the image pinned in values.yaml ($BS_IMAGE)" bs_image
  check "portal answers through the ingress (http://portal.$DOMAIN/healthcheck)" bs_health 24
  check "the portal's CSP does not upgrade HTTP requests to HTTPS (no TLS here)" bs_csp_http 24
  check "Argo CD token of the portal can read applications" bs_token_reads 6
  check "Argo CD token of the portal cannot sync (read-only)" bs_token_no_sync 6
  check "Postgres data survives a restart of the Backstage pod (criterion 11)" bs_persist
  check "sign-in redirects to GitHub with the OAuth App and this portal's callback (criterion 2)" bs_signin 12
  check "catalog has kruzer-platform and kruzer-portal (GitHub discovery; criterion 3)" bs_components 60
  check "catalog has the user devjuank (catalog/org.yaml)" bs_user 12
  check "TechDocs of kruzer-platform and kruzer-portal build and serve (criterion 3)" bs_techdocs 12
  check "kruzer-portal has its Argo CD link (catalog module, environment URLs)" bs_links 24
fi

# --- External Secrets end to end (T14, acceptance criterion 7) ----------------------
# Writes a new random value to the demo path in the backend and checks that it reaches
# the Kubernetes Secret. Values are compared by hash and never printed.
if [ "$(values_cfg '.components.secretsDemo.enabled')" = true ] && [ "$(values_cfg '.components.openbao.enabled')" = true ]; then
  sha()          { shasum -a 256 | cut -d' ' -f1; }
  es_synced()    { kubectl -n kruzer-demo get externalsecret example -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"'; }
  demo_secret()  { kubectl -n kruzer-demo get secret example -o jsonpath='{.data.message}' | base64 -d; }
  demo_exists()  { [ -n "$(demo_secret)" ]; }
  demo_matches() { [ "$(demo_secret | sha)" = "$expected_sha" ]; }

  echo "External Secrets end to end (OpenBao → Secret)"
  check "ExternalSecret kruzer-demo/example synced" es_synced 36   # ESO backs off after a sealed backend
  check "Secret kruzer-demo/example exists" demo_exists 6
  new_value="verify-$(openssl rand -hex 12)"
  expected_sha="$(printf '%s' "$new_value" | sha)"
  # Like bao_root_q, but forwards the caller's stdin after the token line.
  bao_root_in() { { jq -r '.root_token' "$init_file"; cat; } | kubectl -n openbao exec -i openbao-0 -- sh -c "read -r BAO_TOKEN; export BAO_TOKEN; $1"; }
  if printf '%s' "$new_value" | bao_root_in 'bao kv put -mount=secret platform/demo/example message=-' >/dev/null 2>&1; then
    unset new_value
    check "a new value in OpenBao reaches the Secret (≤ 2 min, compared by hash)" demo_matches 24
  else
    fail "could not write a new value to OpenBao"
  fi
fi

# --- Observability: Prometheus, Grafana, Alertmanager (T15, criteria 6 and 8) -------
if [ "$(values_cfg '.components.monitoring.enabled')" = true ]; then
  # Grafana API as admin. The password goes from the Secret to curl through stdin
  # (-K -): never printed, never on a command line.
  grafana_api() {
    local path=$1 resolve=() pw
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "grafana.$DOMAIN:80:$INGRESS_IP")
    pw="$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)"
    printf 'user = "admin:%s"\n' "$pw" | curl -sf --max-time 10 -K - ${resolve[@]+"${resolve[@]}"} "http://grafana.$DOMAIN$path"
  }
  grafana_secret() { kubectl -n monitoring get externalsecret grafana-admin -o json | jq -e '.status.conditions[]? | select(.type == "Ready") | .status == "True"'; }
  grafana_login()  { grafana_api /api/user | jq -e '.login == "admin"'; }
  grafana_dash()   { [ "$(grafana_api '/api/search?type=dash-db' | jq 'length')" -gt 10 ]; }
  grafana_data()   { grafana_api '/api/datasources/proxy/uid/prometheus/api/v1/query?query=up' | jq -e '.data.result | length > 0'; }
  # Criterion 6: what Git says is what the running Grafana uses.
  grafana_git()    {
    local want
    want="$(yq -r '.grafana."grafana.ini".users.default_theme' "$REPO_ROOT/platform/monitoring/values.yaml")"
    [ "$(grafana_api /api/admin/settings | jq -r '.users.default_theme')" = "$want" ]
  }
  prom_ready()     { [ "$(http_code prometheus /-/ready)" = 200 ]; }
  prom_api() {
    local path=$1 resolve=()
    [ -n "$INGRESS_IP" ] && resolve=(--resolve "prometheus.$DOMAIN:80:$INGRESS_IP")
    curl -sf --max-time 10 ${resolve[@]+"${resolve[@]}"} "http://prometheus.$DOMAIN$path"
  }
  # Criterion 16 (D11): every scraped series carries env and cluster from values.yaml.
  ENV_LABEL="$(values_cfg '.env')"
  CLUSTER_LABEL="$(values_cfg '.cluster.name')"
  prom_count() { prom_api "/api/v1/query?query=$(jq -rn --arg q "$1" '$q|@uri')" | jq -r '.data.result[0].value[1] // "0"'; }
  env_labels() {
    local all labelled
    all="$(prom_count 'count(up)')"
    labelled="$(prom_count "count(up{env=\"$ENV_LABEL\",cluster=\"$CLUSTER_LABEL\"})")"
    [ "$all" -gt 0 ] && [ "$all" = "$labelled" ]
  }
  external_labels() {
    prom_api /api/v1/status/config | jq -r '.data.yaml' \
      | yq -e ".global.external_labels.env == \"$ENV_LABEL\" and .global.external_labels.cluster == \"$CLUSTER_LABEL\""
  }
  am_ready()       { [ "$(http_code alertmanager /-/ready)" = 200 ]; }

  echo "Observability (Prometheus, Grafana, Alertmanager)"
  check "Grafana admin credentials synced from the backend (ExternalSecret)" grafana_secret 12
  check "Grafana login through the ingress with that password (http://grafana.$DOMAIN/)" grafana_login 24
  check "cluster dashboards loaded" grafana_dash 12
  check "Prometheus datasource returns data" grafana_data 24
  check "Grafana runs the value in Git (users.default_theme)" grafana_git 6
  check "Prometheus ready (http://prometheus.$DOMAIN/)" prom_ready 12
  check "every scraped series carries env=$ENV_LABEL and cluster=$CLUSTER_LABEL" env_labels 24
  check "Prometheus external labels are env=$ENV_LABEL and cluster=$CLUSTER_LABEL" external_labels 12
  check "Alertmanager ready (http://alertmanager.$DOMAIN/)" am_ready 12
fi

# --- Repository and security (criteria 9, 10, 11) ----------------------------------
gitleaks_clean() { gitleaks git --redact --no-banner --config "$REPO_ROOT/.gitleaks.toml" --exit-code 1 "$REPO_ROOT"; }
# CI of the commit Argo CD runs (HEAD of the tracked branch). Right after a push it may
# still be running: the retries wait for it.
ci_green() {
  local head
  head="$(git -C "$REPO_ROOT" ls-remote origin "refs/heads/$REVISION" | cut -f1)"
  [ "$(gh run list --repo "$REPO_SLUG" --commit "$head" --workflow ci --json conclusion --jq '.[0].conclusion')" = success ]
}
# Sensitive material lives outside the repo, readable only by the owner.
local_material_private() {
  local f
  for f in "$KUBECONFIG_FILE" "$KRUZER_HOME/deploy-key" ${init_file:+"$init_file"}; do
    [ -f "$f" ] && [ "$(file_mode "$f")" = 600 ] || return 1
    case "$f" in "$REPO_ROOT"/*) return 1 ;; esac
  done
}
no_sensitive_tracked() {
  ! git -C "$REPO_ROOT" ls-files | grep -Ei '(^|/)(kubeconfig[^/]*|[^/]*\.kubeconfig|\.env(\..*)?|[^/]*\.(pem|key|p12|pfx|tfstate)|deploy-key(\.pub)?|openbao-init[^/]*\.json|id_(rsa|ed25519)[^/]*)$'
}
# Every image actually running has a tag or digest, and it is not "latest".
running_images_pinned() {
  ! kubectl get pods -A -o json \
    | jq -r '.items[].spec | (.containers + (.initContainers // []))[].image' | sort -u \
    | awk -F/ '{ last=$NF } last !~ /[:@]/ || last ~ /:latest$/ { print; bad=1 } END { exit !bad }'
}

echo "Repository and security"
check "gitleaks: no secrets in the whole Git history" gitleaks_clean
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  check "CI green for the commit Argo CD runs" ci_green 36
else
  warn_check "CI status not checked (gh not authenticated)"
fi
check "kubeconfig, deploy key and OpenBao init material outside the repo, mode 600" local_material_private
check "no kubeconfig, key, .env, state or init file tracked in Git" no_sensitive_tracked
check "every running image has a pinned tag (no latest)" running_images_pinned

echo "Access from this machine"
if curl -s -o /dev/null --max-time 5 "http://argocd.$DOMAIN/"; then
  pass "*.$DOMAIN resolves"
else
  warn_check "*.$DOMAIN doesn't resolve here (not a cluster problem): run 'make dns-check'"
fi

echo
if ((failed)); then echo "verify FAILED"; exit 1; fi
echo "verify OK"
