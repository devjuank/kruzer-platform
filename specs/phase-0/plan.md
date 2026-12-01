# Phase 0 — Technical plan

Status: **proposed, pending approval**. Nothing is implemented until Juank approves it.

Sources: `specs/phase-0/spec.md`, `docs/architecture.md` and the reference project `rke2-gitops-observability` (from it come the VM with Multipass + cloud-init, the `verify.sh` approach, the nip.io `dns-check`, the fix for the Ingress status and the already tested kube-prometheus-stack values).

---

## 1. Guiding principle: two layers, one contract

The repo is split into **two independent layers**:

| Layer | What it does | Varies per environment | Command |
|---|---|---|---|
| **Infra** | Creates the cluster (nodes, Kubernetes, CNI, network) and hands over a kubeconfig and the cluster's data | **Yes**: one provider per environment (`infra/rke2-local/` today; `infra/eks/` in the future) | `make infra-up ENV=local` |
| **Platform** | Bootstrap of Argo CD and, from there, everything else through GitOps | **Not in the code**: only each environment's values change | `make platform-up ENV=local` |

`make up` = `infra-up` + `platform-up`. `make down` = `infra-down`.

**Contract between the layers.** Each infra provider, when it finishes, leaves in `~/.kruzer/<env>/`:
- `kubeconfig` (permissions 600);
- `cluster.yaml`, with the cluster data only known at runtime (nothing sensitive): `domain` and, if applicable, `ingressIP`.

The platform layer **only reads that contract**. It does not know whether the cluster is RKE2 on Multipass or EKS. To add EKS in the future, write `infra/eks/` (Terraform/OpenTofu) that fulfils the same contract, plus `clusters/eks/`. The platform layer is not touched.

**Rule to decide which layer each thing goes in:** what the provider creates or configures (nodes, CNI, EKS managed addons like EBS CSI, IAM and Pod Identity, AWS load balancers) goes in **infra**. What is a Kubernetes app goes in **platform**, with Argo CD, even if it is used in only one environment (for example, local-path or OpenBao are enabled locally with a per-environment toggle).

---

## 2. Decisions that need your OK

| # | Topic | Problem | Recommendation |
|---|---|---|---|
| D1 | **VM RAM** | The spec proposes 16 GB, but the Mac has **16 GB in total**. | **10 GB** by default (configurable). The next phases will squeeze the host: decide on the lightweight profile or the cloud before phase 2. |
| D2 | **Domain with a dynamic IP** | nip.io carries the VM's IP, which DHCP assigns. It cannot be in Git. | The cluster data only known at runtime is handed over by the infra layer in `cluster.yaml` (§1), and the bootstrap injects it into the root app. On EKS the domain is fixed and comes from Terraform. |
| D3 | **StorageClass** | RKE2 has no volume provisioner; OpenBao needs a PVC. | **local-path-provisioner** as an Argo CD app, enabled only locally. On EKS: EBS CSI as an addon (infra layer). |
| D4 | **OpenBao unseal** | When the VM restarts, OpenBao starts sealed. | `make platform-up` detects whether it is sealed and unseals it with the key in `~/.kruzer/local/`. There is also `make unseal`. 1 key share locally. |
| D5 | **OpenBao configuration** | Mounts, auth and policies are not Kubernetes resources. | An idempotent script. The policies live in Git. Later, OpenTofu. Only applies locally: on EKS the backend is AWS Secrets Manager. |
| D6 | **Branch Argo CD follows** | Argo CD only sees what is pushed. | Direct commits to `main` and a push per task in phase 0. The branch is configurable. **I need your OK to push.** |
| D7 | **Deploy key** | `make up` should not have manual steps. | It registers itself as read-only with `gh`. It is part of the platform bootstrap (it is Argo CD's credential), not of the infra. |
| D8 | **Upstream Traefik** (changes an assumption of the spec) | The spec assumed the Traefik bundled with RKE2, which is configured with `HelmChartConfig`, a resource that only exists in RKE2. EKS does not ship Traefik. | **Disable RKE2's Traefik and install the official Traefik chart with Argo CD** in every environment. This fulfils the architecture ("the same in every environment"). Only the values change: hostPort locally, a LoadBalancer Service behind an NLB on EKS. |
| D9 | **CNI** | Phase 4 needs to filter egress by domain, and the architecture mentions Cilium. Changing the CNI with the cluster running is expensive. | **Decided: Cilium** (`cni: cilium`, chart `rke2-cilium` 1.20.400 on RKE2 v1.36.6), and also on EKS. It filters by domain natively (FQDN policies) and ships Hubble. The RKE2 chart comes with `cni.chainingMode: portmap`, so hostPort works (Traefik locally). It is an infra layer decision: it changes nothing in the platform. |
| D10 | Spec folder | It was in `specs.md/`. | Already renamed to `specs/`. |

Note: the machine has the reference project's `rke2` VM (stopped). Kruzer uses another VM (`kruzer`). Better not to have both running at the same time.

---

## 3. Versions (pinned)

Checked on 2026-12-01.

| Component | Version | Where it is defined |
|---|---|---|
| Ubuntu (VM) | 24.04 LTS arm64 | `clusters/local/infra.yaml` |
| RKE2 | `v1.36.6+rke2r2` | `clusters/local/infra.yaml`. **Verified in T4**: EKS supports Kubernetes 1.36 since 2026-06-02 (platform `eks.3`; [AWS announcement](https://aws.amazon.com/about-aws/whats-new/2026/06/amazon-eks-distro-kubernetes-version-1-36)). With 14 months of standard support, the estimated end is August 2027: before moving to production, check the [EKS versions page](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions-standard.html) and upgrade both layers together. |
| Traefik (chart `traefik`) | `42.4.3` | `clusters/local/values.yaml`. v43.0.0 came out a week ago and is a new major: we wait. |
| Argo CD (chart `argo-cd`) | `10.20.2` (Argo CD `v3.6.3`) | `clusters/local/values.yaml` |
| local-path-provisioner | `v0.0.37` | `clusters/local/values.yaml` |
| OpenBao (chart `openbao`) | `0.30.8` (OpenBao `v2.7.3`) | `clusters/local/values.yaml` |
| External Secrets Operator | `2.15.0` | `clusters/local/values.yaml` |
| kube-prometheus-stack | `94.3.0` | `clusters/local/values.yaml`. If the new major breaks something, go back to 93.10.1 (validated in the reference). |

Local tools (`make check-tools`): `multipass`, `kubectl`, `helm` (v4), `yq`, `jq`, `gh`, `gitleaks`, `kubeconform` and `shellcheck`. In CI they are installed with a pinned version and checksum (gitleaks `v8.30.1`, kubeconform `v0.8.0`, helm `v4.3.2`), and the actions are pinned by SHA.

---

## 4. Repo structure

```
kruzer-platform/
├── Makefile                       # Dispatches to the infra layer by ENV, and runs the platform layer
├── README.md
├── .gitignore  .gitleaks.toml  .githooks/pre-commit
├── .github/workflows/ci.yml
│
├── infra/                         # INFRA LAYER: one provider per folder
│   └── rke2-local/
│       ├── cloud-init.yaml        # Pinned RKE2, bundled Traefik disabled, CNI
│       ├── up.sh                  # Creates or starts the VM; writes kubeconfig + cluster.yaml
│       └── down.sh
│   #   eks/                       # FUTURE (not created in phase 0): Terraform/OpenTofu, same contract
│
├── bootstrap/                     # PLATFORM LAYER: provider-agnostic start of the cluster
│   ├── bootstrap.sh               # Deploy key → Argo CD → repo Secret → root app
│   └── root-app.yaml
│
├── apps/                          # App of apps chart (the same for every environment)
│   ├── Chart.yaml
│   └── templates/                 # project.yaml + one Application per component, with an `enabled` toggle
│
├── clusters/                      # The only thing that changes per environment
│   └── local/
│       ├── infra.yaml             # Infra layer config: provider, VM, RKE2 version, CNI
│       ├── values.yaml            # Platform config: repo, versions, enabled components
│       └── overrides/             # Per-environment values of each component (storage, replicas, exposure)
│           ├── traefik.yaml
│           ├── openbao.yaml
│           ├── secret-stores.yaml
│           └── monitoring.yaml
│
├── platform/                      # Common config of each component (environment-independent)
│   ├── argocd/values.yaml
│   ├── traefik/values.yaml
│   ├── local-path/values.yaml
│   ├── openbao/{values.yaml, policies/}
│   ├── external-secrets/values.yaml
│   ├── secret-stores/             # Local chart: ClusterSecretStore "platform-secrets" (backend from values)
│   ├── monitoring/{values.yaml, manifests/}
│   └── secrets-demo/
│
├── scripts/
│   ├── lib.sh  wait-apps.sh  openbao-init.sh  lint.sh  verify.sh
│
├── docs/architecture.md
└── specs/phase-0/{spec,plan,tasks}.md
```

**Values in two layers.** Each Argo CD Application uses `platform/<c>/values.yaml` (what is common) + `clusters/<env>/overrides/<c>.yaml` (what belongs to the environment), in that order. To add EKS, files are **added** in `clusters/eks/`, without touching the existing ones.

**Nothing RKE2-specific outside `infra/rke2-local/`.** `platform/`, `apps/` and `bootstrap/` use no RKE2 resources (`HelmChart`, `HelmChartConfig`) or Multipass commands. `make lint` checks it with a grep.

---

## 5. Configuration in one place (per environment)

Each piece of data is defined once:

```yaml
# clusters/local/infra.yaml — read only by infra/rke2-local/
provider: rke2-local
vm:   { name: kruzer, cpus: 4, memory: 10G, disk: 80G, image: "24.04" }
rke2: { version: v1.36.6+rke2r2, cni: canal }     # cni per D9
```

```yaml
# clusters/local/values.yaml — read by the bootstrap and by Argo CD (root app)
env: local
repo: { url: git@github.com:devjuank/kruzer-platform.git, revision: main }
# domain / ingressIP: come from ~/.kruzer/local/cluster.yaml (infra contract)
components:
  argocd:          { enabled: true, repo: https://argoproj.github.io/argo-helm, chart: argo-cd, version: 10.20.2 }
  traefik:         { enabled: true, repo: https://traefik.github.io/charts, chart: traefik, version: 42.4.3 }
  localPath:       { enabled: true, repo: https://github.com/rancher/local-path-provisioner.git, path: deploy/chart/local-path-provisioner, version: v0.0.37 }
  openbao:         { enabled: true, repo: https://openbao.github.io/openbao-helm, chart: openbao, version: 0.30.8 }
  externalSecrets: { enabled: true, repo: https://charts.external-secrets.io, chart: external-secrets, version: 2.15.0 }
  secretStores:    { enabled: true, backend: openbao }   # on EKS: aws-secrets-manager
  monitoring:      { enabled: true, repo: https://prometheus-community.github.io/helm-charts, chart: kube-prometheus-stack, version: 94.3.0 }
  secretsDemo:     { enabled: true }
```

The repo owner only appears in `repo.url`. The registry (GHCR) is added here in phase 1.

---

## 6. Commands

**Infra layer** (`make infra-up ENV=local` → `infra/rke2-local/up.sh`):
1. If the VM does not exist, it creates it with `multipass launch` and the cloud-init rendered with the RKE2 version and the CNI. If it exists and is stopped, it starts it. If it is running, it does nothing.
2. cloud-init: installs pinned RKE2, **disables the bundled Traefik with `ingress-controller: none`** (confirmed in T4 in the [RKE2 documentation](https://docs.rke2.io/networking/networking_services): RKE2 installs no ingress controller; preferred over `disable: rke2-traefik`, which according to community reports leaves a stray CRD job), configures the CNI and adds the IP to `tls-san`. Traefik's CRDs are installed by the upstream chart.
3. Writes `~/.kruzer/local/kubeconfig` (600) and `~/.kruzer/local/cluster.yaml` (`domain: <IP>.nip.io`, `ingressIP: <IP>`).

`make infra-down ENV=local`: `multipass delete --purge` and deletes `~/.kruzer/local/` except the deploy key.

`ENV=eks` answers "provider not implemented" today (decided by the `provider` field of `clusters/<env>/infra.yaml`).

**Platform layer** (`make platform-up ENV=local`, which only reads the contract):
1. `check-tools`.
2. **Deploy key**: generates `~/.kruzer/deploy-key` (ed25519) if it does not exist and registers it with `gh` as read-only (D7).
3. **Argo CD**: if it is not installed, `helm template` of the pinned chart with `platform/argocd/values.yaml` → `kubectl apply --server-side`. `helm template` is used instead of `helm install` so that no Helm release competes with Argo CD, which adopts the resources.
4. **Repository secret** from the private key, through stdin and without printing it.
5. **Root app** with `clusters/<env>/values.yaml` + `domain`/`ingressIP` from the contract. If the IP changes, running the command again updates the hostnames.
6. **OpenBao** (only if enabled in the environment): waits for the pod and runs `scripts/openbao-init.sh`.
7. **wait**: every app `Synced` and `Healthy`. Then, `dns-check` and `urls`.

Others: `make verify`, `make lint`, `make hooks`, `make unseal`, `make status`, `make argocd-password` and `make grafana-password`. The last two copy to the clipboard (`pbcopy`) and print nothing.

---

## 7. Argo CD: app of apps and self-management

- The root app points to `apps/` and renders the `AppProject platform` and one Application per component with `enabled: true`.
- **Self-management**: the `argocd` Application uses the same chart, version and values as the bootstrap. A change to `platform/argocd/values.yaml` is applied on its own (criterion 5).
- `automated: { prune: true, selfHeal: true }`, retry with backoff and `ServerSideApply=true`. The CRDs carry `Prune=false`.
- **Health of the child Applications** added in `configs.cm`, so the sync waves really wait.
- `AppProject platform`: only allows this repo and the chart repos of the config as sources.
- Values taken from the reference: `server.insecure`, no Dex or notifications, tuned resources. SSO arrives with Keycloak (phase 4).

---

## 8. Secrets: OpenBao + External Secrets

**Neutral store.** There is a single `ClusterSecretStore` called **`platform-secrets`**. No `ExternalSecret` names the backend. The local chart `platform/secret-stores/` renders the provider from `backend`: `openbao` locally and, in the future, `aws-secrets-manager` with Pod Identity on EKS. Migrating is changing one value: no service is touched.

**Path convention** (the same in OpenBao and AWS Secrets Manager): `platform/<namespace>/<name>` for the platform and, later, `services/<service>/<name>`.

**OpenBao** (local only, namespace `openbao`):
- Standalone, persistent on a PVC (local-path) and 1 replica. Not dev mode.
  - **Deviation (T10):** the plan said raft storage. Chart 0.30.8 (OpenBao 2.7) uses **pebbledb** by default for standalone mode, and that default is kept. Raft had been chosen as "the same path as a future HA", but OpenBao only runs locally (on EKS the backend is AWS Secrets Manager), so that argument does not apply. The chart's default means less custom configuration.
- UI at `bao.<domain>`, HTTP locally. `server.authDelegator.enabled: true`.
- The readiness probe (`bao status`) fails while sealed: the app stays `Progressing` and the following waves wait.

**`scripts/openbao-init.sh`** (idempotent; never prints keys or tokens):
1. If not initialized: `bao operator init -key-shares=1 -key-threshold=1` → `~/.kruzer/local/openbao-init.json` (600). If the file exists and OpenBao is not initialized, it fails instead of overwriting it.
2. If sealed: unseal.
3. Configuration: KV v2 at `secret/`, Kubernetes auth, policy `external-secrets` from Git (read-only on `secret/data/platform/*`) and role `external-secrets` for ESO's service account.
4. Seed, only if the path does not exist: `platform/monitoring/grafana-admin` (random password, straight into OpenBao) and `platform/demo/example` (non-sensitive example value).

When the VM restarts, the `Secret`s already materialized still exist. `make platform-up` or `make unseal` solves the sealing.

**External Secrets Operator**: the same in every environment, with common values.

**Working example** (`secrets-demo`, namespace `kruzer-demo`): an `ExternalSecret` with a 1-minute refresh. `verify.sh` writes a new value and compares hashes, never values (criterion 7).

**Grafana**: an `ExternalSecret` in `monitoring` (wave -1 inside the app) creates `grafana-admin`, which the chart uses with `admin.existingSecret`. Grafana only takes the password on first start: if it changes, the pod has to be restarted. Documented.

---

## 9. Ingress, observability and sync order

**Traefik (upstream, D8)**:
- Common: IngressClass `traefik` as default and entrypoints `web`/`websecure`.
- Local override: hostPort 80/443 on the node, `ClusterIP` Service and `providers.kubernetesIngress.ingressEndpoint.ip = ingressIP`. This is what, in the reference, kept the Ingresses from staying `Progressing`.
- EKS override (future): `LoadBalancer` Service with NLB annotations and `publishedService` enabled.
- Hostnames: `argocd.`, `grafana.`, `prometheus.`, `alertmanager.` and `bao.` + `<domain>`.

**kube-prometheus-stack**: values from the reference, with Alertmanager enabled (the spec asks for it). No persistence and 1 day of retention locally (override). Control plane monitors disabled (on RKE2 they listen on 127.0.0.1; on EKS the control plane is managed: it applies too). `serviceMonitorSelectorNilUsesHelmValues: false`. Criterion 6: change a Grafana value in Git and see it through the API.

**Sync waves:**

| Wave | Apps |
|---|---|
| -3 | `argocd`, `traefik`, `local-path` |
| -2 | `openbao` (stays `Progressing` until the unseal) |
| -1 | `external-secrets` |
| 0 | `secret-stores` |
| 1 | `monitoring`, `secrets-demo` |

---

## 10. Portability to EKS (what will be needed and what will not)

| Part | On EKS | Effort |
|---|---|---|
| `apps/`, `bootstrap/`, `platform/*`, Argo CD, ESO, Traefik, kube-prometheus-stack | No code changes | None |
| Environment config | `clusters/eks/{infra.yaml, values.yaml, overrides/}` | New files |
| Creating the cluster | `infra/eks/` with Terraform/OpenTofu: VPC, EKS, Graviton nodes, CNI, EBS CSI addon, ESO Pod Identity, NLB. Writes the same contract (`kubeconfig` + `cluster.yaml`) | New work, not rework |
| Secrets | `secretStores.backend: aws-secrets-manager`; same paths. OpenBao disabled | One value + loading the values |
| Storage | local-path disabled; EBS StorageClass from the addon | One toggle |
| Exposure, TLS and DNS | NLB + Route53 + certificates (cert-manager or ACM): new platform components | New work (gap #12 of the architecture) |
| Persistence, high availability, backups | Overrides for replicas and persistence; remote metrics storage | Per-environment values, later |
| Private repo | Deploy key → GitHub App (already planned) | Small |

**Decisions made today that protect portability:**
1. Two layers with a contract (§1).
2. Upstream Traefik in every environment (D8).
3. Common values + per-environment overrides (§4).
4. Neutral `ClusterSecretStore`, `platform-secrets` (§8).
5. Nothing RKE2-specific outside `infra/rke2-local/`, checked by the lint.
6. A Kubernetes minor version supported by EKS (§3).
7. arm64 locally and **Graviton (arm64)** on EKS. Multi-arch images anyway.
8. CNI chosen with both environments in mind (D9).

---

## 11. Hygiene, lint and CI

- **`.gitignore`** (first commit): `.env*`, `kubeconfig*`, `*.kubeconfig`, `*.pem`, `*.key`, `*.p12`, `*.tfstate*`, `.terraform/`, `.kruzer/`, `.claude/settings.local.json`, `.DS_Store` and editor files.
- **Pre-commit**: `.githooks/pre-commit` with `gitleaks git --staged`, enabled with `make hooks`. No Python framework.
- **`make lint`**:
  1. All YAML parses.
  2. `helm template apps/` per environment → `kubeconform`.
  3. `helm template` of each upstream chart with common values + the environment's overrides → `kubeconform`.
  4. Local charts and own manifests → `kubeconform`.
  5. `shellcheck` of scripts and hooks.
  6. Pinned versions: fails with `latest`, empty values or `HEAD`.
  7. **Portability**: fails if `helm.cattle.io` or `multipass` appears outside `infra/`.
- **CI**: `pull_request` and `push` to `main`, GitHub-hosted runners, `contents: read`, no secrets and no `pull_request_target`. Jobs: `gitleaks` (full history) and `lint`.

---

## 12. Verification (`make verify ENV=local`)

`scripts/verify.sh` (✔/✘ with retries), only against the contract (kubeconfig + `cluster.yaml`):
- Node `Ready`; pods `Running` or `Completed`.
- Every Application `Synced` and `Healthy`.
- OpenBao initialized and unsealed; `platform-secrets` `Ready`.
- ESO end to end with a value change (hash).
- Grafana: login through the ingress, datasource with data and dashboards loaded.
- Argo CD and OpenBao UIs through the ingress.
- nip.io resolves (warning, not a failure).

Criteria 5 and 6 are verified by hand once, with a real commit.

---

## 13. Known risks

- **kube-prometheus-stack 94.x**: if it breaks, go back to 93.10.1.
- **Self-managed Argo CD**: broken values can leave it unable to sync. Mitigation: lint before the commit and `make platform-up FORCE=1` reinstalls it.
- **Upstream Traefik on RKE2**: confirm that the bundled Traefik is properly disabled and that hostPort does not clash with anything (T5/T8).
- **Memory**: 10 GB is enough for phase 0; the next ones squeeze the host (D1).
- **VM IP change**: the API certificate keeps the old IP. It may require `make down && make up`. Recorded in the troubleshooting.

---

## 14. Implementation results: deviations and findings

Phase 0 was implemented and accepted (T19, 2026-12-01). This record gathers what changed with respect to the plan and what was learned while implementing.

**Deviations from the plan:**

| Topic | Plan | Implemented | Why |
|---|---|---|---|
| OpenBao storage | raft | pebbledb (default of chart 0.30.8) | OpenBao only runs locally, so the HA argument does not apply (§8) |
| `make verify`, `make up`, `make down` | T16-T17 | from T8, and they grow per task | Juank's request: repeatable checks and green CI on every task |
| Documentation | one README | short README + topic `docs/` (T18b) | More phases are coming; ready for TechDocs (phase 1) |
| Risks of §13 | — | kube-prometheus-stack 94.x and upstream Traefik on RKE2 worked without changes | — |

**Findings during implementation** (each one was fixed and, where it applies, covered by `verify` or `lint`):

- **CI vs. macOS:** `mktemp -t` without `XXXXXX` works on macOS but not on Linux. CI was red for 6 commits without anyone checking. Since then, green CI is part of closing every task.
- **macOS bash 3.2:** no `mapfile`, and empty arrays fail with `set -u`.
- **`grep -q` after a pipe:** with `pipefail`, it can cause SIGPIPE in the previous command and make a check fail at random. It only showed up in T19.
- **RKE2 + Cilium:** the operator comes with 2 replicas and on a single node one stays `Pending`. Set to 1 from cloud-init.
- **VM restart:** the API takes a while to answer even though the kubeconfig already exists; `up.sh` waits for it.
- **Upstream charts:**
  - local-path-provisioner used `busybox:latest` for its helper pod. `lint` now validates every rendered image, including those embedded in ConfigMaps.
  - Traefik 42.x changed the access logs key.
  - Traefik 3.7 does not have `reportNodeInternalIPs` yet.
- **ESO:** after OpenBao was sealed, ESO retries with exponential backoff (up to ~16 min) and ignores the `refreshInterval`. After an unseal, `openbao-init.sh` forces the resync (`force-sync`). Also, `make up` waits for every `ExternalSecret` to be synced.
- **ESO + Argo CD:** the cert-controller injects CAs into the webhook and the CRDs. They are ignored with `ignoreDifferences` and `RespectIgnoreDifferences`.
- **Argo CD polls Git every ~2-3 min:** `wait-apps.sh` and `verify` wait for the root app to be on the latest commit. Otherwise, an old state could be taken as good.
- **Grafana:** uses ~500Mi on start; the limit went up to 768Mi.
- **Strict idempotency:** the contract files are only rewritten if they change, and two `make up` in a row change nothing.
- **Network transients:** chart downloads in CI are retried.

**Acceptance (T19):** `make down` → `make up` from scratch (8 min 51 s, no manual steps) → `make verify` (55 ✔). The VM got another IP (`.6`) and everything adjusted on its own. Details per criterion are in `tasks.md` (T19).

**Pending for the next phases:**
- Host capacity (D1): the VM already uses ~5.5 GB of 10. Decide on the lightweight profile or the cloud before phase 2.
- OpenBao's root token is kept in `~/.kruzer/` for local convenience. Evaluate revoking it after configuring.
- TLS, metrics persistence and backups are still out of scope.
