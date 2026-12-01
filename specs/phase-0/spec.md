# Phase 0 — Platform base

## Goal

Have a local Kubernetes cluster, reproducible with one command, where **Argo CD deploys every base component from this repo**. It is the base on which the next phases are built (portal, agents, etc.).

## Why

- Everything that comes afterwards (Backstage, LiteLLM, the agent runtime) is deployed through GitOps. Without this base, there is no platform.
- It has to be reproducible: destroying and recreating the environment has to be routine, not a risk.

## Scope

1. **Local cluster**
   - A local VM created from the Makefile, with single-node **RKE2**.
   - **Traefik** as ingress. Check whether the chosen RKE2 version includes it; if not, install it in the bootstrap.
   - The kubeconfig is stored outside the repo (`~/.kruzer/`).
2. **GitOps bootstrap**
   - The Makefile installs **Argo CD** (Helm, pinned version) and creates a root app (app-of-apps pattern) that points to this repo.
   - The repo is **private**: Argo CD reads it with a **read-only deploy key**. The private key is generated outside the repo and loaded into the cluster during the bootstrap; it is never committed.
   - After the bootstrap, Argo CD manages itself from the repo.
3. **Secrets**
   - **OpenBao** deployed by Argo CD, persistent (not in dev mode).
   - Initialization and unseal documented and automated with a script. The unseal keys and the root token stay **outside the repo** (`~/.kruzer/`).
   - **External Secrets Operator** deployed by Argo CD, with a `ClusterSecretStore` to OpenBao using Kubernetes auth.
   - A **working example**: an `ExternalSecret` that reads a value from OpenBao and materializes it as a Kubernetes `Secret`.
4. **Base observability**
   - **kube-prometheus-stack** (Prometheus + Grafana + Alertmanager) deployed by Argo CD.
   - Grafana reachable through the ingress, with the cluster dashboards the chart ships.
   - The Grafana admin password arrives through External Secrets, not hardcoded.
5. **Access**
   - Argo CD, Grafana and OpenBao reachable from the browser through Traefik, with hostnames under the configured domain.
6. **Repo hygiene**
   - `.gitignore`, pre-commit hook with gitleaks, and a GitHub Actions workflow that runs gitleaks and the lint on every PR.
   - `README.md` with: requirements, `make up`, `make down`, how to unseal, URLs and basic troubleshooting.
   - All variable configuration (repo owner, domain, VM resources, versions) in one place.

## Out of scope

- Backstage, Keycloak, LiteLLM, Temporal, Langfuse, RabbitMQ, Loki and Tempo (next phases).
- TLS with real certificates (cert-manager): locally, HTTP or Traefik's self-signed certificates are enough.
- Multi-node cluster, EKS and Terraform for the cloud.
- Backups.

## Assumptions (confirm or change before approving the plan)

| Assumption | Proposed value |
|---|---|
| Where the VM runs | Local, with **Multipass** (Mac with Apple Silicon, Ubuntu 24.04 arm64), provisioned with cloud-init |
| VM resources | **4 vCPU, 16 GB of RAM, 80 GB of disk** (configurable). 8 GB is probably enough for this phase, but not for the next ones |
| RKE2 | A pinned version that **includes Traefik** (validated in the reference project with v1.36.6) |
| Local domain | **nip.io** (`<service>.<VM-IP>.nip.io`), without editing `/etc/hosts`. Include the macOS resolver workaround if needed |
| Repo | `kruzer-platform`, private, personal GitHub account |

## Reference project: `rke2-gitops-observability`

There is a previous project (repo `devjuank/rke2-gitops-observability`, available locally) that already solves part of this phase: VM with Multipass and cloud-init, RKE2 with Traefik, kube-prometheus-stack, Argo CD, hostnames with nip.io, a Makefile and a verification script.

**Use it as a starting point, not as a destination:**
- **Reuse what already works**: the VM creation (`infra/cloud-init.yaml`), the `Makefile` targets (`up`, `down`, `urls`), the approach of `scripts/verify.sh` and the decisions in `docs/DECISIONS.md`.
- **What changes in Kruzer**:
  - in the reference, the Makefile installs monitoring and Argo CD only syncs the app; in Kruzer, **Argo CD manages everything** (app-of-apps, including itself), and the Makefile only does the bootstrap;
  - in the reference, the Makefile creates the secrets; in Kruzer they go through **OpenBao + External Secrets**;
  - the reference has no private repo with a deploy key.
- **Read only what is relevant**: `Makefile`, `infra/`, `scripts/`, `deploy/monitoring/`, `deploy/argocd/` and `docs/`. Ignore `app/` (the Go service) and the release workflows: they do not apply to this phase.

## Acceptance criteria

1. From a clean machine (with the README's requirements installed), **`make up` leaves everything working** with no manual steps, except the OpenBao unseal if the design requires it and it is documented.
2. **`make down` destroys the environment** completely, and a new `make up` recreates it.
3. **`make up` is idempotent**: running it twice in a row neither fails nor duplicates resources.
4. In the Argo CD UI, **every app is `Synced` and `Healthy`**.
5. **Argo CD manages itself**: a change to its configuration in the repo is applied on its own, without running commands.
6. **A change in Git is reflected in the cluster** without intervention (for example, change a Grafana value and see it applied).
7. **The External Secrets example works**: a value written in OpenBao shows up in a Kubernetes `Secret`, and if it changes in OpenBao, it is updated.
8. **Grafana** is reachable through the ingress, with login (password through External Secrets) and cluster dashboards with data.
9. **gitleaks finds nothing** in the whole history of the repo, and the CI workflow passes green.
10. **No sensitive value is in the repo**: kubeconfig, deploy key, unseal keys, root token and passwords live outside the repo or in OpenBao.
11. **Every version is pinned.**
12. The README lets another person (or an agent) bring up the environment without help.

## Questions to resolve in the plan

- How to install RKE2 in the VM (Multipass cloud-init or a script over SSH) and whether it includes Traefik.
- How to unseal OpenBao practically locally (a script that reads the keys from `~/.kruzer/`) and what happens when the VM restarts.
- Folder structure of the repo (for example, `bootstrap/`, `apps/`, `platform/<component>/`, `clusters/local/`).
- Sync order between apps (sync waves): for example, OpenBao before External Secrets, and External Secrets before Grafana.
