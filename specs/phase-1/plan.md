# Phase 1 — Technical plan

Status: **approved (2026-12-01)**, with the decisions in §2. GitHub organization: **`kruzer-platform`** (Free plan).

Sources: `specs/phase-1/spec.md`, `docs/architecture.md`, `specs/phase-0/plan.md` (conventions), the Backstage source and docs (`backstage/backstage` v1.57.4, `docs/ai/mcp-actions.md`), and the GitHub API (checked on 2026-12-01).

---

## 1. Shape of the phase

Two repos, one flow:

```
              kruzer-portal (new)                                kruzer-platform (existing)
  ┌───────────────────────────────────────────┐        ┌────────────────────────────────────────────┐
  │ Backstage app  + plugin "kruzer" (actions) │  CI →  │ apps/templates/backstage.yaml   (image tag)│
  │ templates/go-service/ (template + skeleton)│ GHCR   │ apps/templates/cloudnative-pg.yaml         │
  │ Dockerfile, CI, template test              │        │ apps/templates/services.yaml (ApplicationSet)
  └───────────────────────────────────────────┘        └────────────────────────────────────────────┘
                       │ scaffolder (UI or MCP create_service)               ▲ SCM provider generator
                       ▼                                                     │ (repos with topic kruzer-service)
              <service> repo (public by default) ── CI: verify → image → tag bump in deploy/overlays/local ──┘
```

- **One action, two interfaces**: the UI form and the MCP tool `create_service` both end in the scaffolder's task engine running the same template (§8).
- **Nothing touches the infra layer.** Everything new is an Argo CD app or a Backstage change.

---

## 2. Decisions (approved 2026-12-01)

D1–D3 came from a clash between the spec and how GitHub works on a free personal account (CLAUDE.md, rule 5). Juank resolved D1 and D2 by moving Kruzer to a GitHub organization. The spec's assumption "personal account, private repos" is replaced by these decisions (recorded in `docs/architecture.md`).

| # | Topic | Problem | Recommendation |
|---|---|---|---|
| D1 | **Protecting `main`** | Branch protection and rulesets are not available on private repos of a free personal account (`403 Upgrade to GitHub Pro`). | **Approved: organization `kruzer-platform` (Free plan), public platform repos.** Rulesets are free on public repos, so `scripts/protect-main.sh` applies the same ruleset to `kruzer-platform` and `kruzer-portal` (§10). No GitHub Pro. The history was already treated as public (gitleaks since the first commit). Juank created the org and transferred `kruzer-platform` on 2026-12-01; T0b makes the platform follow the new URL. A `pre-push` hook that refuses `main` is added as a local safety net. |
| D2 | **Who creates the service repos** | A GitHub App installation token cannot create repos in a personal account. It can in an organization. | **Approved: the `kruzer` GitHub App, owned by and installed on the org (all repositories), creates the service repos** with the scaffolder's built-in `publish:github`. No fine-grained PAT. Permissions in §7. |
| D3 | **Callback URL of the OAuth App** | The portal URL is `portal.<VM-IP>.nip.io`, and the IP changes when the VM is recreated. An OAuth App has one callback URL. | **Approved fallback (T1 ✘ on the `http://nip.io` callback)**: the OAuth App's callback is `http://portal.<VM-IP>.nip.io/api/auth/github/handler/frame`. When `make up` sees that the IP changed since the last run (it keeps the last one in `~/.kruzer/<env>/`), it prints the exact callback URL to paste in the OAuth App settings. This is the only manual step after the one-time setup, and only when the VM is recreated with a new IP. GitHub has no API to update an OAuth App, so it cannot be automated. Local only: EKS has a real, stable domain. |
| D4 | **Deployment of created services** | See §6. | **Approved**: ApplicationSet with the SCM Provider generator (GitHub, repos with the `kruzer-service` topic, App credentials) in `kruzer-platform`. The manifests live in the service repo (`deploy/base` + `deploy/overlays/<env>`, kustomize; see §6.1). The service's CI pushes the image `:<sha>` and then commits the new tag to `deploy/overlays/local/kustomization.yaml` (`[skip ci]`). Consequence: in phase 1 the generated repos do not protect `main` (the CI bot commits to it). Revisit in phase 2, when agents open PRs: org rulesets with a bypass actor make it possible on public repos. |
| D5 | **Credential of the `kruzer-platform` repo** | Argo CD needs it to read `kruzer-platform` **before** ESO and OpenBao exist. | **Approved**: keep the deploy key for `kruzer-platform` (it moved with the repo). The App is only for the service repos, through an ExternalSecret (`repo-creds` for `https://github.com/<org>/`). No bootstrap chicken-and-egg, and `make up` stays idempotent. The repo is public now, so the key is not strictly needed to read it; keeping it costs nothing and covers a future private repo. |
| D6 | **GHCR pull secret** | T1: GHCR creates every org package as **private**, even from a public repo, and the App's token cannot pull them (403 with `packages: read`). | **Approved (2026-12-01, after T1): a pull secret in every namespace.** A **classic PAT of Juank with only `read:packages`**, loaded into OpenBao (`platform/registry/ghcr-pull`). A `ClusterExternalSecret` creates `ghcr-pull` in every namespace labelled `kruzer.io/registry-pull=true`: `backstage` and every service, public or private. The template always renders `imagePullSecrets`. Trade-off: the cluster holds a read-only token tied to Juank's user; a machine user or a GitHub App flow can replace it later. |
| D7 | **Secrets of the services vs. the platform** | With one `ClusterSecretStore` and a policy that also reads `services/*`, a service namespace could read `platform/backstage/github-app`. In phase 2 agents will write service manifests. | **Approved: two stores with the same backend**, with separate OpenBao roles and policies: `platform-secrets` (policy `platform/*`, only namespaces without the `kruzer.io/service` label) and `service-secrets` (policy `services/*`, only namespaces with that label), using ESO's `conditions.namespaceSelector`. |
| D8 | **MCP authentication** | The spec asks for a static external access token. Backstage 1.57 also supports CIMD (OAuth for MCP clients). | **Approved: static MCP token for v1**, generated by the platform into OpenBao (`platform/backstage/mcp-token`), restricted with `accessRestrictions`, read by Claude Code through a `headersHelper` script that fetches it from the cluster: never stored on disk, never printed (§8). **CIMD/OAuth in phase 4**, with Keycloak. |
| D9 | **E2E in `make verify`** | Creating a service on every `make verify` creates a repo, an image and a namespace (~5 min, GitHub API quota). | **Approved**: `make verify` runs the fast checks. `make verify-e2e` runs create → `Synced`/`Healthy` → ingress → metrics → MCP → cleanup. Acceptance (T24) runs both. |
| D10 | **How a new portal image reaches the cluster** | Argo CD only applies `kruzer-platform`. | **Approved**: the portal's CI pushes `ghcr.io/<org>/kruzer-portal:<sha>`. A one-line PR in `kruzer-platform` bumps `components.backstage.image.tag`. |
| D11 | **`env`/`cluster` labels: external labels are not visible locally** | The spec asks for Prometheus external labels. In Prometheus, `external_labels` are only attached when data **leaves** Prometheus (remote write, federation, alerts to Alertmanager). Local PromQL queries and Grafana dashboards do not see them, so criterion 16 ("all metrics carry the labels; `make verify` checks it") could not be checked locally. | **Both, from the same values** (§5.1): `prometheusSpec.externalLabels` (what the spec asks for, and what the future central store on AWS receives), **plus** a **default scrape class** (Prometheus Operator `scrapeClasses`, `default: true`) whose relabelings add `env` and `cluster` to every scraped target, so local queries and dashboards carry them too (**approved**). External labels never override labels already present, so the two do not conflict. Both features exist in the pinned chart (kube-prometheus-stack `94.3.0`). |
| D12 | **How a service opts into an environment** | The spec asks for an environment-aware deployment mechanism without fixing how. | The ApplicationSet of each cluster uses **its own environment's overlay** (`deploy/overlays/<env>`, `<env>` from `clusters/<env>/values.yaml`) and the SCM Provider generator's **`pathsExist` filter** on that path (supported by the pinned Argo CD). A service is deployed to an environment **only if its repo has that overlay**. Adding `deploy/overlays/prod` is how a service opts into `prod`. No per-service list to maintain in `kruzer-platform`. See §6.1. **Approved.** |

---

## 3. Versions (pinned)

Checked on 2026-12-01. Each task re-checks its own versions before pinning them.

| Component | Version | Where it is defined |
|---|---|---|
| Backstage | `1.57.4` (`@backstage/create-app` `0.9.4`) | `kruzer-portal/backstage.json` + `yarn.lock` |
| `@backstage/plugin-mcp-actions-backend` | `0.2.4` | `kruzer-portal` `yarn.lock` |
| Argo CD plugin | `@roadiehq/backstage-plugin-argo-cd` `2.13.1` + `-backend` `4.9.0` | `kruzer-portal` `yarn.lock` |
| Node.js | 24 LTS (pinned patch in `.nvmrc` and the Dockerfile) | `kruzer-portal` |
| mkdocs-techdocs-core | pinned in `kruzer-portal/requirements-techdocs.txt` | Backstage image |
| Backstage Helm chart | `2.12.0` | `kruzer-platform/clusters/local/values.yaml` |
| CloudNativePG chart | `0.29.2` (operator `1.30.2`) | `kruzer-platform/clusters/local/values.yaml` |
| Postgres (portal) | `ghcr.io/cloudnative-pg/postgresql:18.7-202611300810-minimal-trixie` (chosen in T5: dated tags are immutable, while `18.7-minimal-trixie` is rebuilt; `minimal` because Backstage needs no extensions) | `platform/backstage/` |
| Go (template) | `1.27.4` | template `go.mod` + Dockerfile |
| golangci-lint (template) | `v2.15.0` | template `Makefile` + CI |
| Go MCP SDK (`/mcp` option) | `github.com/modelcontextprotocol/go-sdk`, pinned in T15 | template `go.mod` |
| Runtime image of the services | `gcr.io/distroless/static:nonroot`, pinned by digest | template `Dockerfile` |

Actions in all CIs are pinned by SHA. Tools are installed with a pinned version and checksum, as in phase 0.

---

## 4. Repository structure

### `kruzer-platform` (additions)

```
apps/templates/
  cloudnative-pg.yaml        # operator (wave -1)
  registry-pull.yaml         # ClusterExternalSecret ghcr-pull (wave 1)
  argocd-github.yaml         # App repo-creds for the services' repos (wave 1)
  backstage.yaml             # CNPG Cluster + ExternalSecrets + chart (wave 2)
  services.yaml              # AppProject "services" + ApplicationSet (wave 3)
platform/
  cloudnative-pg/values.yaml
  registry-pull/             # ClusterExternalSecret
  argocd-github/             # ExternalSecret → repo-creds secret
  backstage/{values.yaml, manifests/}   # Cluster, ExternalSecrets, RBAC for the k8s plugin
  services/                  # nothing per service: the ApplicationSet discovers them
  openbao/policies/{external-secrets.hcl, external-secrets-services.hcl}
  secret-stores/templates/   # + service-secrets store (D7)
clusters/local/
  values.yaml                # + github.owner, registry, cluster.name, the new components
  overrides/{backstage.yaml, cloudnative-pg.yaml}
scripts/
  protect-main.sh            # ruleset on main for a public repo of the org (D1)
  secret-load.sh             # load a provided value into OpenBao from a file or stdin
  argocd-backstage-token.sh  # read-only Argo CD token for Backstage → OpenBao (if missing)
  mcp-headers.sh             # headersHelper for Claude Code (D8)
  verify-e2e.sh
catalog-info.yaml            # Component kruzer-platform + TechDocs annotation
mkdocs.yml                   # TechDocs over docs/
```

### `kruzer-portal` (new)

```
packages/app/                # frontend: home page, entity pages (k8s, Argo CD, links)
packages/backend/            # new backend system; plugins wired in src/index.ts
plugins/kruzer-backend/      # pluginId "kruzer": MCP actions + catalog processor for links
templates/go-service/
  template.yaml
  skeleton/                  # the generated repo (see §7)
  test/                      # template test (renders with the real fetch:template action)
catalog/org.yaml             # User juank, Group platform, System kruzer
catalog-info.yaml  mkdocs.yml  docs/
app-config.yaml              # local dev
app-config.production.yaml   # in-cluster: everything from env vars, no values
Dockerfile  .github/workflows/ci.yml
CLAUDE.md                    # adapted from kruzer-platform's
.gitignore  .gitleaks.toml  .githooks/{pre-commit,pre-push}
```

---

## 5. Configuration in one place

`clusters/local/values.yaml` gains the owner and the registry (the pending item from phase 0). The owner appears **only** there.

```yaml
env: local                     # already exists (phase 0)
cluster:
  name: kruzer-local           # new: the `cluster` label (EKS: kruzer-prod, kruzer-staging)
github:
  owner: kruzer-platform       # the organization (D1); written only here
registry: ghcr.io              # images: <registry>/<github.owner>/<name>
repo:
  name: kruzer-platform        # url derived: git@github.com:<owner>/<name>.git
  revision: main
components:
  cloudnativePg: { enabled: true, repo: https://cloudnative-pg.github.io/charts, chart: cloudnative-pg, version: 0.29.2 }
  backstage:     { enabled: true, repo: https://backstage.github.io/charts, chart: backstage, version: 2.12.0,
                   image: { repository: kruzer-portal, tag: <sha> } }   # registry + repository
  registryPull:  { enabled: true }
  argocdGithub:  { enabled: true }
  services:      { enabled: true, topic: kruzer-service }
```

- `repo.url` no longer exists: the URL is derived from `github.owner` + `repo.name` in one place per language (`apps.repoURL` in `apps/templates/_helpers.tpl`, `platform_repo_url` in `scripts/lib.sh`). A lint check fails if code or config (`apps/`, `bootstrap/`, `platform/`, `scripts/`, `infra/`, `clusters/`, `Makefile`, `.github/`) writes the owner in a `github.com` or `ghcr.io` reference. Docs and specs may mention it: the org and this repo share the name `kruzer-platform`, so a plain grep of the name would be meaningless.
- In `kruzer-portal` the owner arrives as an env var (`KRUZER_GITHUB_OWNER`), set by the Argo CD app from the same values. The template receives it from config, not from a hardcoded string.
- The domain keeps coming from the infra contract. Backstage gets `portal.<domain>` and the Argo CD / Grafana / OpenBao base URLs from the Application's values.

### 5.1 Environment identity (spec "Environments", item 1)

- **Where it comes from**: `env` (already in `clusters/<env>/values.yaml` since phase 0) and the new `cluster.name`. They are the only source. `apps/templates/monitoring.yaml` injects them into the chart through `valuesObject`, like the domain today. Nothing is hardcoded in `platform/monitoring/values.yaml`.
- `cluster.name` merges with the `cluster.domain` and `cluster.ingressIP` that the bootstrap injects (same `cluster` key, different fields). Lint fails if `env` or `cluster.name` is missing in any `clusters/<env>/values.yaml`.
- **Prometheus** (D11):
  - `prometheusSpec.externalLabels: {env, cluster}`: for anything that leaves Prometheus (Alertmanager today, the central store on AWS later);
  - a default scrape class with two `replace` relabelings (`target_label: env` and `cluster`): every series stored locally carries them.
- **Grafana**: no dashboard changes in this phase. The labels are available for an `env`/`cluster` variable when there is more than one environment to look at.
- **Logs and traces**: same labels when Loki and Tempo arrive (phase 3), from the same values. Recorded in `docs/architecture.md`.

---

## 6. Deploying the created services (open question 1)

| Option | Manifests | Image tag | Verdict |
|---|---|---|---|
| A. PR to `kruzer-platform` per service and per release | `kruzer-platform` | PR per release | Every deploy waits for Juank's merge: breaks criterion 6 ("deployed automatically"). |
| B. ApplicationSet, tag from the generator's `sha` | service repo | Argo CD uses the head SHA | No write-back, but Argo CD deploys before CI pushes the image: `ImagePullBackOff` and `Degraded` on every change. |
| **C. ApplicationSet + CI tag bump (chosen, D4)** | service repo `deploy/overlays/<env>` | CI commits `newTag` to the `local` overlay after pushing | Fully automatic, Git stays the truth, no new component. |
| D. Argo CD Image Updater | service repo | controller | One more component, not in the spec. |

**Mechanism:**
- `apps/templates/services.yaml` renders an `ApplicationSet` with the **SCM Provider generator** (`github.owner`, `allBranches: false`, filter `repositoryMatch` + topic `kruzer-service` through the label filter, **`pathsExist: [deploy/overlays/<env>]`** (D12), `appSecretName` = the App repo-creds, `requeueAfterSeconds: 120`). `<env>` is rendered from `clusters/<env>/values.yaml`.
- Each repo produces `Application` `<repo>` → `path: deploy/overlays/<env>`, namespace `<repo>` (labels `kruzer.io/service=<repo>`, `kruzer.io/registry-pull=true` through `managedNamespaceMetadata`), project `services`.
- **Domain patch**: the ApplicationSet adds a kustomize patch with the Ingress host `<repo>.<domain>`. The service repo holds no IP or domain.
- **AppProject `services`**: `sourceRepos: https://github.com/<owner>/*`, any namespace on the local cluster, **no cluster-scoped resources** (only `Namespace`, through `CreateNamespace`), and no `ClusterRole`, `RoleBinding` to cluster roles, or `ExternalSecret` that points to `platform-secrets` (D7 enforces the last one in ESO).
- **The scaffolder sets the topic** when it creates the repo, so the generator picks it up within 2 minutes.
- **Deleting a service** (cleanup in `verify-e2e`): delete the repo → the generator removes the Application → prune. The namespace is deleted by the script.

### 6.1 Services across environments (spec "Environments", item 2)

**Layout of a service repo** (generated by the template, §9):

```
deploy/
  base/                     # Deployment, Service, Ingress, ServiceMonitor: identical in every environment
    kustomization.yaml
  overlays/
    local/                  # the only overlay generated in phase 1
      kustomization.yaml    # resources: ../../base; images: newTag (bumped by CI); local sizing
```

- **What goes where**: `base` holds everything that does not depend on the environment. An overlay holds only the differences: image tag, replicas, resources, and later environment-specific config. Domains never appear in the repo: the ApplicationSet of each cluster patches the Ingress host (§6).
- **Environment-aware delivery** (D12): each cluster's ApplicationSet deploys `deploy/overlays/<its env>`, and only for repos where that path exists. `local` deploys every service with a `local` overlay. A future `prod` cluster ignores a service until the service adds `deploy/overlays/prod`.
- **CI**: on `main`, the service's CI builds `:<sha>` and bumps the tag **only in `overlays/local`**. It never touches another environment's overlay.
- **Template test** (§9) builds `deploy/overlays/local`, which includes the base.

**Promotion path `local` → `prod`** (documented here, **not implemented in phase 1**: there is no `prod` cluster yet):

1. **Opt in, once per service**: a PR in the service repo adds `deploy/overlays/prod/` (`resources: ../../base`, prod sizing: replicas, resources, PodDisruptionBudget). Once merged, the `prod` cluster's ApplicationSet picks it up (`pathsExist`).
2. **Promote a version**: a PR in the service repo that sets `images[].newTag` in `deploy/overlays/prod/kustomization.yaml` to a SHA **already running in `local`**. The image is the same artifact (built once, promoted by tag, never rebuilt). The PR diff shows exactly which version goes to prod.
3. **Who opens and merges the PR**: a person from the UI (a Backstage action, later) or an agent through MCP (phase 2+). Merging to prod needs a human: the architecture's autonomy policy keeps production deploys as a human-only approval, at least at first.
4. **Rollback**: a PR (or `git revert`) that sets the previous SHA in the `prod` overlay.
5. **Guard rails to add when `prod` exists**: protect `main` in service repos, `CODEOWNERS` on `deploy/overlays/prod/`, and a CI check that the promoted tag exists in GHCR and was built from a commit on `main`.
6. **`staging`** (if it ever exists) slots in between: same mechanism, `overlays/staging`, promote `local` → `staging` → `prod`.

The platform itself (`kruzer-platform`) promotes differently: each cluster's root app tracks a Git ref (`repo.revision`). That design belongs to the EKS phase and is recorded in `docs/architecture.md`.

---

## 7. GitHub integration (open questions 2 and 7)

**`kruzer` GitHub App** (D2): owned by the org `kruzer-platform` and installed on it with **All repositories** (it has to see repos created later). Backstage's GitHub integration uses it for everything, including creating repos (built-in `publish:github`).

| Permission | Access | Used by |
|---|---|---|
| Metadata | read | everything (mandatory) |
| Contents | read/write | catalog discovery, TechDocs, Argo CD, ApplicationSet (read); initial commit of a new service (write) |
| Administration | read/write | creating the service repo, setting its topics and visibility |
| Workflows | read/write | the initial commit includes `.github/workflows/ci.yml`, which GitHub only accepts with this permission |

No webhooks in this phase (catalog discovery polls every 5 min). Events can come later with the review agent (phase 3). Argo CD and the ApplicationSet use the same App, so their installation tokens could write too: they are only used for reads, and splitting a read-only App out is a small change if it is ever needed.

**OAuth App** for sign-in: owned by the org, callback per D3.

**Secrets** (all through External Secrets; nothing in Git):

| OpenBao path | Content | Origin |
|---|---|---|
| `platform/backstage/github-oauth` | client id + secret of the OAuth App | `make secret-load` (Juank) |
| `platform/backstage/github-app` | app id, private key | `make secret-load` |
| `platform/registry/ghcr-pull` | classic PAT `read:packages` (D6) | `make secret-load` |
| `platform/backstage/postgres` | user + password for CNPG | generated by `openbao-init.sh` (seed) |
| `platform/backstage/mcp-token` | static MCP token | generated (seed) |
| `platform/backstage/argocd-token` | read-only Argo CD token | generated by `argocd-backstage-token.sh` |
| `platform/argocd/github-app` | same App, as Argo CD `repo-creds` | `make secret-load` writes both paths |

**`make secret-load NAME=<name> [FILE=path]`** reads from a file or stdin and writes to the allow-listed path. Same pattern as `docs/secrets.md` (token and value through stdin to the pod, `-` as the value). It never echoes, and it refuses unknown names. The one-time creation of the OAuth App, the GitHub App and the `read:packages` PAT is documented step by step in `docs/getting-started.md`. These are the only manual steps (criterion 1).

**Surviving `make down`**: OpenBao is recreated with the VM, so the provided values would be lost. `make secret-load` also keeps a copy in `~/.kruzer/secrets/<name>` (600, outside the repo, like the deploy key and the unseal keys; CLAUDE.md rule 7), and `openbao-init.sh` re-seeds any missing path from there. `make down` keeps `~/.kruzer/secrets/`. So `make up` from scratch needs no manual step after the one-time setup (criterion 1).

**Bootstrap without the values**: if a provided secret is missing, `make up` finishes and **warns** with the exact `make secret-load` command, and the `backstage` app stays `Degraded`. Generated values never need a human.

---

## 8. Backstage and the platform MCP (open question 3)

**Plugins in the portal (new backend system):**
- `auth-backend` + `github-provider`, resolver `usernameMatchingUserEntityName`. Users come from `catalog/org.yaml` (no org sync: there is one user).
- Catalog: GitHub entity provider over the org `github.owner` (all repos, `catalog-info.yaml` at the root, every 5 min, App credentials). Static location for `catalog/org.yaml` and the templates.
- TechDocs: `builder: local`, generator `runIn: local` (mkdocs inside the image), publisher `local` on the pod's filesystem. Docs are regenerated on first view after a restart. This is enough locally. In EKS, CI builds with an S3 publisher (open question 5 answered: **local**, because there is no object storage locally yet).
- Kubernetes plugin: in-cluster service account `backstage` with a read-only `ClusterRole` (pods, deployments, replicasets, services, ingresses, HPAs, events). Entities link by the annotation `backstage.io/kubernetes-id`.
- Argo CD (Roadie): backend with a read-only Argo CD local account `backstage` (`apiKey` capability, `role:readonly`). Its token is generated by `argocd-backstage-token.sh` and stored in OpenBao only if missing. Annotation `argocd/app-name`.
- **Links to Argo CD and Grafana**: a catalog processor in `plugins/kruzer-backend` adds them to every entity with `backstage.io/kubernetes-id`, built from config (domain + app name + Grafana dashboard "Kubernetes / Compute Resources / Namespace"). A `catalog-info.yaml` cannot contain the domain, because it changes with the VM IP.
- Home page: links to Argo CD, Grafana and OpenBao from config, plus catalog search and the starred entities.

**MCP actions: what exists and what is written:**

| v1 tool | Built-in action that does the work | Written in `plugins/kruzer-backend` |
|---|---|---|
| `find_service` | `catalog:query-catalog-entities`, `catalog:get-catalog-entity` | wrapper: free-text search on Components → repo (source location), owner, stack (`kruzer.io/stack` tag), links |
| `get_service_docs` | `techdocs:get-techdocs-metadata` | wrapper: docs URL + metadata + `dependsOn`/`providesApis` relations |
| `get_deploy_status` | none (the Argo CD plugin has no actions) | new: Argo CD API (same read-only token as the UI) → sync, health, revision, image |
| `list_templates` | `catalog:query-catalog-entities` (kind Template) | wrapper: name, title, description, parameters schema |
| `create_service` | `scaffolder:dry-run-template`, `scaffolder:execute-template` | wrapper: `dryRun: true` by default; real run returns the task id and the repo URL |

- **Why wrappers instead of exposing the built-ins**: the tool names and the outputs are the contract that phase 2 agents rely on ("intent tools, not raw infrastructure"). The built-in catalog actions return whole entities, which costs many tokens. `backend.actions.pluginSources: [kruzer]` exposes only our 5 tools, and `mcpActions.namespacedToolNames: false` keeps the spec's names. T1 checks that the actions registry accepts `snake_case` names. If it does not, the names are `find-service`, etc., and the deviation is recorded.
- **Same action for UI and MCP (criterion 9)**: the UI posts to the scaffolder's `/v2/tasks`. `create_service` calls the scaffolder (`execute-template` → the same task engine, template and steps). There is no second creation logic. `verify-e2e` checks that both kinds of task appear in the scaffolder's task list for the same template.
- **Attributes**: the 4 read tools are `readOnly: true, idempotent: true`. `create_service` is `readOnly: false, destructive: false` and idempotent on the name: if the repo already exists, it fails with a clear error instead of creating a second one.
- **Unit tests** with `@backstage/backend-test-utils` (mock catalog, mock Argo CD API, mock scaffolder).

**MCP authentication (open question 4, D8):**
- `backend.auth.externalAccess`: `type: static`, `subject: mcp-local`, token from the env var `MCP_TOKEN` (from `platform/backstage/mcp-token`), `accessRestrictions` limited to the plugins the actions use (`mcp-actions`, `catalog`, `scaffolder`, `techdocs`, `kruzer`).
- Local Claude Code: `make mcp-setup` runs `claude mcp add --transport http --scope user kruzer http://portal.<domain>/api/mcp-actions/v1` with `headersHelper: <repo>/scripts/mcp-headers.sh`. The script reads the token from the `backstage` Secret through the local kubeconfig and prints the header JSON only to Claude Code. **The token is never stored on disk or shown in the terminal.**

---

## 9. "Go service" template

**Parameters**: `name` (DNS-1123, unique: checked against the catalog), `description`, `owner` (default `group:platform`), `visibility` (`public` | `private`, default **`public`**), `withMcp` (boolean, default false).

**Visibility trade-off**, documented in the template's description and in `kruzer-portal/docs/templates/go-service.md`: on the org's Free plan, **private repos cannot protect `main`** (rulesets need the Team plan) and **have a limited quota of Actions minutes**, while public repos have both for free. Both visibilities use the `ghcr-pull` secret (D6). Moving to the Team plan is the path if private repos ever need `main` protection.

**Steps**: `fetch:template` (skeleton) → `publish:github` (built-in, App credentials, `repoVisibility` from the parameter, topic `kruzer-service`, default branch `main`) → `catalog:register` → output links (repo, catalog entity, Argo CD app).

**Generated repo** (everything in spec §4):

```
cmd/server/main.go            # net/http, graceful shutdown, slog JSON logs
internal/httpapi/             # GET /hello (example), /healthz, /readyz; /metrics (client_golang)
internal/mcp/                 # only with withMcp: Streamable HTTP /mcp, one example tool
*_test.go                     # handler tests (httptest)
Makefile                      # verify = fmt-check + vet + golangci-lint + test -race; build; image
.golangci.yml
Dockerfile                    # multi-stage → distroless static:nonroot, UID 65532, no secrets
.github/workflows/ci.yml      # PR: gitleaks + verify + build (no push)
                              # main: + buildx linux/arm64,linux/amd64 → ghcr.io/<owner>/<name>:<sha>
                              #       + tag bump in deploy/overlays/local/kustomization.yaml ([skip ci], GITHUB_TOKEN)
deploy/base/                  # kustomize: Deployment, Service, Ingress, ServiceMonitor
                              #   pod: runAsNonRoot, readOnlyRootFilesystem, no privilege escalation,
                              #   drop ALL caps, seccomp RuntimeDefault, automountServiceAccountToken: false,
                              #   requests/limits, probes on /healthz and /readyz,
                              #   imagePullSecrets ghcr-pull (always, D6)
deploy/overlays/local/        # the only overlay in phase 1: image tag + local sizing (§6.1)
AGENTS.md                     # commands, conventions, verification, base security rules
catalog-info.yaml             # Component (owner, system kruzer, tag go), kubernetes-id, argocd/app-name, techdocs-ref
mkdocs.yml  docs/index.md
.gitignore  .gitleaks.toml  .githooks/pre-commit
```

- **First deploy**: the initial commit's `deploy/overlays/local/kustomization.yaml` points to tag `initial`. The first CI run on `main` builds the image and bumps the tag. The ApplicationSet creates the app as soon as it sees the topic. It stays `Progressing`/`Degraded` for the 2–3 minutes until the first image exists, then becomes `Healthy`. `verify-e2e` waits for that.
- **Template test** (in `kruzer-portal` CI, the most important test): `templates/go-service/test/render.test.ts` runs the **real** `fetch:template` action (`@backstage/plugin-scaffolder-node-test-utils`) on the skeleton with sample values. Matrix: `withMcp` true and false, `visibility` public and private. On the output, CI runs: `make verify`, `docker buildx build --platform linux/arm64`, `kustomize build deploy/overlays/local | kubeconform -strict` (with the ServiceMonitor CRD schema), a check that `deploy/base` holds no image tag and that `deploy/overlays/local` is the only overlay, gitleaks over the generated tree, and a check that no `${{ values.* }}` is left unrendered.

---

## 10. Git workflow and `main` protection (open question 8)

- `scripts/protect-main.sh <owner/repo> <check>...` creates or updates (idempotent, by name) a **ruleset** `main` on the default branch: no deletion, no force push, PR required (0 approvals, so Juank can merge his own PRs), required status checks (the CI job names), squash merge only (repo setting). `make protect-main REPO=<name>` calls it, and it is applied to both repos. Both are public repos of the org, where rulesets are free (D1).
- `.githooks/pre-push` in both repos refuses a push to `main` (a local safety net in every case).
- Generated service repos are not protected in phase 1 (D4). Private ones could not be on the Free plan anyway.

---

## 11. Sync waves

| Wave | Apps | New |
|---|---|---|
| -3 | `argocd`, `traefik`, `local-path` | |
| -2 | `openbao` | |
| -1 | `external-secrets`, **`cloudnative-pg`** | ✔ |
| 0 | `secret-stores` (+ `service-secrets`, D7) | changed |
| 1 | `monitoring`, `secrets-demo`, **`registry-pull`**, **`argocd-github`** | ✔ |
| 2 | **`backstage`** (inside: ExternalSecrets -1, CNPG `Cluster` 0, chart 1) | ✔ |
| 3 | **`services`** (AppProject + ApplicationSet) | ✔ |

Argo CD ships a health check for the CNPG `Cluster`, so wave 2 really waits for the database.

---

## 12. Lint, verify and CI

**`make lint`** (kruzer-platform) adds: rendering of the new apps, CNPG and ApplicationSet schemas in kubeconform, the "owner only in values.yaml" check, and the new scripts in shellcheck. `mkdocs.yml` is validated by checking that every `nav` entry exists.

**`make verify`** (fast, each task adds its checks):
- Environment labels (criterion 16, D11): every series of `up` carries `env` and `cluster` equal to the values in `clusters/<env>/values.yaml` (`count(up) == count(up{env="<env>",cluster="<name>"})`), and the running Prometheus config has the same `external_labels` (`/api/v1/status/config`).
- CNPG operator ready; `portal-db` `Cluster` healthy; Backstage `Ready`; `http://portal.<domain>/healthcheck` → 200.
- Sign-in configured: `/api/auth/github/start` redirects to `github.com/login/oauth/authorize` with the expected `redirect_uri`.
- Catalog (with the MCP token): `component:kruzer-platform`, `component:kruzer-portal` and the `go-service` template exist; TechDocs metadata of both components responds.
- MCP: `tools/list` returns exactly the 5 tools; `find_service kruzer-portal` returns its repo; `get_deploy_status backstage` returns `Synced`/`Healthy`.
- `ghcr-pull` exists in `backstage`; the running Backstage image is the tag from `values.yaml`.
- Postgres persistence (criterion 11): a marker row written by `verify` survives a deletion of the Backstage pod.
- Images and charts pinned; gitleaks on the history; CI green on the commit Argo CD runs (as in phase 0).

**`make verify-e2e`** (D9): `create_service` dry run → real run (name `e2e-<timestamp>`) → repo with every file in scope, public by default (including `deploy/base` and `deploy/overlays/local`, criterion 17) → the Application's path is `deploy/overlays/local` → CI green (`gh run watch`) → image in GHCR → app `Synced`/`Healthy` → ingress `/hello` 200 → Prometheus target `up` → catalog entity with Kubernetes and Argo CD data → a commit to `main` deploys the new SHA (criterion 6) → cleanup (repo, package, namespace). It needs `gh` with the `delete_repo` and `delete:packages` scopes, which the script checks first. `VISIBILITY=private` runs the same flow for a private service.

**CI of `kruzer-portal`**: `yarn tsc`, `yarn lint:all`, `yarn test:all`, template test, gitleaks (full history), and the image build (multi-arch; push only on `main`). GitHub-hosted runners, `contents: read` except `packages: write` in the push job. The `kruzer-portal` image is private in GHCR like every org package; the cluster pulls it with `ghcr-pull` (D6), no `pull_request_target`.

---

## 13. Capacity

Estimated: Backstage ~600–900 Mi, CNPG operator ~100 Mi, Postgres ~150–250 Mi, each Go service ~20 Mi. That is roughly +1–1.3 GB on top of ~5.5 GB, inside the 10 GB VM.

**Measured in T13** (2026-12-02, at rest, portal deployed without the GitHub features yet):

| What | Memory |
|---|---|
| VM in use (`free -m`) | 4.9 GB of 9.9 GB (5.0 GB available) |
| Backstage | 196 Mi |
| Postgres of the portal (CloudNativePG) | 217 Mi |
| CloudNativePG operator | 30 Mi |
| **Phase 1 so far** | **≈ 440 Mi** |
| Largest namespaces: `kube-system` (RKE2, Cilium), `monitoring`, `argocd` | 1.9 GB, 1.1 GB, 0.5 GB |

Well under the estimate. Backstage will grow with the catalog, TechDocs and the MCP (T16, T23); T24 measures again. The pressure seen on the Mac (14 of 16 GB) came from outside the VM: Docker Desktop's own VM (up to 7.7 GB), used for local image builds, was running at the same time. CI builds the images, so Docker Desktop only needs to run for a local build.

---

## 14. Risks

- **GitHub assumptions**: checked in T1 (§15). D3 and D6 failed and were resolved with the approved fallback (D3) and Juank's decision (D6).
- **Public repos**: whatever is pushed is world-readable at once, including PR branches. gitleaks in the pre-commit hook and in CI is the gate. A leak means rotating the secret immediately (CLAUDE.md, rule 8).
- **The Backstage image is heavy** (Node + mkdocs): multi-arch builds on GitHub runners can take 15+ min. Mitigation: build arm64 natively on `ubuntu-24.04-arm` runners and merge the manifest.
- **Unprotected `main` in the generated repos** (D4): acceptable with one human user. It must be solved before agents write to them (phase 2).
- **TechDocs on the pod's filesystem**: lost on restart and rebuilt on demand. Acceptable locally.
- **SCM Provider generator rate limits**: one call every 2 min with an App token. Negligible.
- **The MCP static token is a shared credential**: restricted by `accessRestrictions`, rotated by deleting the path and running `make up`. Replaced by CIMD with Keycloak in phase 4.

---

## 15. Implementation results: deviations and findings

Filled in as the tasks run (same format as phase 0 §14).

- **2026-12-01, before T0**: Juank created the org `kruzer-platform` and transferred the repo himself (it is public; the read-only deploy key moved with it). T0b only makes the platform follow the new URL.

**T1 — GitHub and Backstage assumptions** (2026-12-01; App `kruzer-platform-app`, App ID 6016921, installation 188055280; throwaway repos `t1-probe-public` and `t1-probe-private`):

| # | Check | Result | Evidence |
|---|---|---|---|
| 1 | An installation token of the App creates a public and a private repo in the org, pushes a first commit with `.github/workflows/ci.yml` and sets the `kruzer-service` topic (D2, §7) | ✔ | Both repos created with the requested visibility; the workflow file is in the repo; topics `["kruzer-service"]`. Installation permissions: administration write, contents write, workflows write, metadata read, packages read |
| 2 | The OAuth App accepts `redirect_uri=http://portal.<IP>.nip.io/api/auth/github/handler/frame` with the callback `http://nip.io/api/auth/github/handler/frame` (D3) | pending | GitHub only validates the `redirect_uri` after sign-in: anonymous requests all get the same login redirect, including a control URL that must fail. Needs a signed-in browser check |
| 3a | An image pushed by Actions (`GITHUB_TOKEN`) from a **public** repo of the org is public | **✘** | Anonymous pull refused (no registry token issued), with and without the `org.opencontainers.image.source` label linking it to the repo. GHCR creates org packages as private |
| 3b | An installation token of the App pulls a private org package (D6) | **✘** | The App has `packages: read`; GHCR issues a registry token, but the manifest request returns 403, for both images |
| 4 | The actions registry accepts `snake_case` action names (§8) | ✔ | Backstage v1.57.4: `DefaultActionsRegistryService.register` only builds the id `<pluginId>:<name>`, with no name validation; `McpService.getToolName` returns `action.name` when `namespacedToolNames` is false |
| 5 | Claude Code runs a `headersHelper` for an HTTP MCP server (D8) | ✔ | Claude Code 2.1.334, server at user scope: the test listener received `Authorization: Bearer <dummy>` produced by the helper. Docs (code.claude.com/docs/en/mcp): the helper runs on each connection, in a shell, 10 s timeout; at local or project scope only after the folder's trust dialog, so `make mcp-setup` registers it at **user** scope |

**Check 2 in a signed-in browser (Juank)**: ✘. Both the portal URL and the control URL show "The redirect_uri is not associated with this application". GitHub does not treat `portal.<IP>.nip.io` as a subdomain of `nip.io` (most likely because `nip.io` is on the public suffix list). D3 falls back to its approved alternative.

**Consequence of 3a and 3b**: "public images need no pull secret" is false for new packages, and the App cannot replace the `read:packages` PAT. Juank chose option A: `ghcr-pull` in every namespace (D6 updated).

**T7 — D6 meets D7**: `ghcr-pull` must reach service namespaces too, but service namespaces cannot read `platform/*` (D7). The `read:packages` token is therefore written to two paths, `platform/registry/ghcr-pull` (through `platform-secrets`, for platform namespaces such as `backstage`) and `services/shared/ghcr-pull` (through `service-secrets`, for service namespaces), and two `ClusterExternalSecret`s select the namespaces with `kruzer.io/registry-pull=true`, split by the `kruzer.io/service` label. Services gain no access they did not have: the token is their pull credential anyway. `services/shared/` is the place for values every service may read. `make verify` checks the credential against GHCR from both kinds of namespace instead of pulling a private test image (the T1 test images were deleted); the first real private pull is the portal image in T12.

**T14–T15 — deviations** (kruzer-portal PR #3):
- **Links processor in its own package**: `plugins/catalog-backend-module-kruzer`, not inside `plugins/kruzer-backend`. Backstage only lets a *catalog module* register processors, so it cannot live in the MCP plugin (§4).
- **Argo CD card through the compatibility layer**: Roadie's `./alpha` export targets an older generation of the new frontend API (0.18) than the app (1.x). The legacy plugin is wrapped with `convertLegacyPlugin` + `EntityCardBlueprint`, and the alpha export is excluded from discovery.
- **The GitHub App integration needs `clientId` and `clientSecret`** in Backstage's config schema, although installation tokens only use the App ID and the private key. The App's client ID is public (in `values.yaml`); `clientSecret` is a documented placeholder, so no unused secret is created.
- **Static MCP token brought forward from T22**, limited to catalog, TechDocs and mcp-actions, so `make verify` can query the catalog in T16. T22 extends it to the scaffolder and the Kruzer actions.
- **Not testable outside the cluster**: Docker Desktop's VM cannot reach the cluster's VM, so the Argo CD card and the Kubernetes tab are only checked in T16.

**T12 — two findings in the cluster**: (1) the first portal image did not start: the Backstage chart sets `APP_CONFIG_backend_listen_port`, which makes `backend.listen` an object, and the image had `listen: ':7007'`. Fixed in kruzer-portal PR #2 (`listen: { port: 7007 }`), deployed by kruzer-platform PR #11. The local smoke test now starts the image with that variable. (2) The check "the Argo CD token cannot sync" sent a sync request without a body: Argo CD answers 415 before checking permissions, so the check could not pass. It now sends a well-formed dry-run request and requires 403.

**T2 — deviation**: `registry` holds only the host (`ghcr.io`), not `ghcr.io/<owner>` as the first draft of §5 showed. GHCR always namespaces images by owner, so writing the owner there would repeat it; image names are `<registry>/<github.owner>/<name>`.
