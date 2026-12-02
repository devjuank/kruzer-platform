# Configuration

## How it is built: two layers

```
infra (changes per environment)         platform (the same in every environment)
make infra-up ENV=local                 make platform-up ENV=local
  infra/rke2-local/  → VM + RKE2           bootstrap/  → deploy key, Argo CD, root app
  infra/eks/ (future, Terraform)           Argo CD     → apps/ + platform/* from Git
            │                                         ▲
            └── contract: ~/.kruzer/<env>/kubeconfig ─┘
                          ~/.kruzer/<env>/cluster.yaml   (domain, ingressIP)
```

- **Infra** creates the cluster and writes the contract. The only RKE2- and Multipass-specific things live in `infra/rke2-local/` (`make lint` enforces it).
- **Platform** only reads the contract. It installs Argo CD once and applies the **root app** (`apps/`, app of apps). From there Argo CD deploys each component from Git, including itself.

Full design and decisions: [`specs/phase-0/plan.md`](../specs/phase-0/plan.md).

### Repo structure

```
Makefile                 entry point: make help
infra/rke2-local/        local infra layer (cloud-init, up.sh, down.sh)
bootstrap/               platform layer: bootstrap.sh and the root app
apps/                    app of apps chart: one Argo CD Application per component
platform/<component>/    common values and own manifests of each component
clusters/<env>/          the only thing that changes per environment:
  infra.yaml             VM, RKE2 version, CNI
  values.yaml            repo, chart versions, enabled components
  overrides/             environment values per component
scripts/                 lint, render, verify, wait-apps, openbao-init
docs/                    this documentation
specs/                   spec, plan and tasks of each phase
```

### Components

| Component | What for | Version |
|---|---|---|
| RKE2 + Cilium | Single-node Kubernetes in a local VM (Multipass) | RKE2 `v1.36.6+rke2r2` |
| Argo CD | GitOps: applies this repo and manages itself | chart `10.20.2` (v3.6.3) |
| Traefik | Ingress (the same in every environment) | chart `42.4.3` |
| local-path-provisioner | Volumes on the node's disk (local only) | `v0.0.37` |
| OpenBao | Secrets backend (local only; on EKS it will be AWS Secrets Manager) | chart `0.30.8` (v2.7.3) |
| External Secrets Operator | Brings the backend's secrets into Kubernetes Secrets | chart `2.15.0` |
| kube-prometheus-stack | Prometheus, Grafana and Alertmanager | chart `94.3.0` |

The source of truth for the versions is [`clusters/local/`](../clusters/local/); this table is a summary.

### Sync order (sync waves)

| Wave | Apps |
|---|---|
| -3 | `argocd`, `traefik`, `local-path` |
| -2 | `openbao` (stays `Progressing` until the unseal, which `make up` does) |
| -1 | `external-secrets` |
| 0 | `secret-stores` (`ClusterSecretStore` `platform-secrets`) |
| 1 | `monitoring`, `secrets-demo` |

## Changing something

Every change to the cluster goes through Git: **commit and push to `main`**, and Argo CD applies it on its own in 2-3 minutes. No `kubectl apply` by hand: self-heal reverts it.

| I want to change | Where |
|---|---|
| VM resources, RKE2 version, CNI | `clusters/local/infra.yaml` (requires `make down && make up`) |
| A chart version, enabling or disabling a component | `clusters/local/values.yaml` |
| A component's values (every environment) | `platform/<component>/values.yaml` |
| A component's values only locally | `clusters/local/overrides/<component>.yaml` |
| GitHub organization (repo owner) | `clusters/local/values.yaml` → `github.owner` (the only place it is written; repo URLs and image names are derived from it) |
| Name or branch of the repo Argo CD follows | `clusters/local/values.yaml` → `repo` |
| Image registry | `clusters/local/values.yaml` → `registry` |

For a one-off test, the infra variables can be overridden when creating the VM (for example, `make up VM_MEMORY=8G`).

### Validate before committing

- `make lint`:
  - validates the YAML and the scripts (shellcheck);
  - requires pinned versions, including the images the charts bring;
  - renders what Argo CD would apply and validates it with kubeconform;
  - checks that the platform layer has nothing RKE2-specific;
  - checks that code and config never write the GitHub owner (it comes from `github.owner`).
- `make scan`: gitleaks over the whole history and the working tree.
- The pre-commit hook (`make hooks`) runs gitleaks on what is about to be committed.

## Adding an environment (for example, EKS)

There is no need to touch `apps/`, `bootstrap/` or `platform/`:

1. `infra/eks/`: a provider (Terraform/OpenTofu) that creates the cluster and writes the same contract (`~/.kruzer/eks/kubeconfig` and `cluster.yaml`).
2. `clusters/eks/infra.yaml` with `provider: eks`.
3. `clusters/eks/values.yaml`: `secretStores.backend: aws-secrets-manager`, `openbao` and `localPath` disabled.
4. `clusters/eks/overrides/`: Traefik behind an NLB, EBS StorageClass, persistence, replicas.

What changes and what does not when moving to EKS: [`specs/phase-0/plan.md`](../specs/phase-0/plan.md) §10.
