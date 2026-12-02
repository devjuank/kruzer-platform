# Phase 1 — Tasks

They run in order, one at a time. Tasks are grouped into **PRs** (one branch per group, `phase-1/<topic>`, squash merge). The repo of each PR is stated, and a PR never mixes repos.

**Closing a task** (as in phase 0):
1. Implement it, and add the task's checks to `make verify` (or to the repo's own tests).
2. `make lint` green (or the repo's CI command locally); gitleaks runs in the pre-commit hook.
3. Commit (Conventional Commits) and push the branch.
4. If it touches the cluster: after the PR merges and Argo CD syncs, `make verify` green. `wait-apps.sh` waits for the root app to reach the latest commit.
5. **CI green** on the PR. A task with red CI is not done.
6. `git status --ignored`: new files that must not be committed go into `.gitignore`.
7. Mark `[x]`.

References: `plan.md` §N and decisions DN (all approved on 2026-12-01). GitHub organization: `kruzer-platform`.

---

## PR 0 — `kruzer-platform` · `phase-1/english`

- [x] **T0 — Switch the repo to English** (spec "Task 0")
  - `git mv specs/fase-0 specs/phase-0` and `git mv specs/fase-1 specs/phase-1`. Fix every reference (`grep -rn "fase-"`: Makefile, scripts, docs, specs, `docs/architecture.md`).
  - Translate `README.md`, `docs/*.md` (including `architecture.md`), `specs/phase-0/{spec,plan,tasks}.md`, and every comment and message in scripts and YAML. Preserve structure, links, tables and decisions. No summarizing.
  - Commit the new `CLAUDE.md` (already in the working tree) and the English `specs/phase-1/spec.md`, plus this `plan.md` and `tasks.md` once approved.
  - Verify: `grep -rniE "\b(que|para|los|las|está|también|según|después)\b"` outside `.git` → no hits (spot-check the false positives). `make lint` green (it also checks relative links and anchors, which catches renamed headings). `grep -rn "fase-"` → nothing. gitleaks clean. CI green. `make verify` green (comments changed in scripts that run against the cluster).

## PR 0b — `kruzer-platform` · `phase-1/org-move`

- [x] **T0b — Follow the transfer to the org `kruzer-platform`** (D1, D5)
  - Done by Juank on 2026-12-01: org created (Free plan), repo transferred, repo public. **Any other transfer or visibility change: ask first.**
  - `git remote set-url origin git@github.com:kruzer-platform/kruzer-platform.git`. Change the owner in `clusters/local/values.yaml` (today inside `repo.url`, the only place it appears; T2 splits it into `github.owner`). Fix any other reference to the old owner (`grep -rn devjuank`, outside the historical phase 0 specs).
  - Verify: `gh api repos/kruzer-platform/kruzer-platform/keys` shows the deploy key, read-only. `make up` → `bootstrap.sh` finds the key on the new slug, and the Argo CD repo secret, the root app and the `platform` AppProject use the new URL. `make verify` green, and `wait-apps.sh` sees the root app on the latest commit **from the new URL**. `make up` twice → no changes. No resource in the cluster mentions the old owner (`kubectl get applications,appprojects,secrets -n argocd -o yaml | grep -c devjuank` → 0; values are not printed). CI green.

## PR 1 — `kruzer-platform` · `phase-1/foundations`

- [x] **T1 — Confirm the remaining GitHub and Backstage assumptions** (§2 D2, D3, D6; §8)
  - Throwaway checks with the real `kruzer` App (created in T4's first step, or a test App with the same permissions), no cluster changes. Results and sources go in `plan.md` §15:
    1. An installation token of the App creates a **public** and a **private** repo in the org, pushes an initial commit with `.github/workflows/*` and sets a topic (D2, §7 permissions).
    2. OAuth App with callback `http://nip.io/api/auth/github/handler/frame` accepts `redirect_uri=http://portal.<IP>.nip.io/api/auth/github/handler/frame` (D3).
    3. GHCR: an image pushed by Actions from a public repo of the org is public (or which setting makes it public). `docker login` with an App installation token pulls a **private** org package. If not, a classic `read:packages` PAT does (D6).
    4. The actions registry accepts `snake_case` action names (§8).
    5. Claude Code `headersHelper` for HTTP MCP servers (D8).
  - Verify: each item has a result (✔/✘) with evidence in §15. Any ✘ → stop and ask before going on. Delete the test repos and the test package.

- [x] **T2 — Owner and registry in one place** (§5)
  - `github.owner: kruzer-platform`, `registry: ghcr.io` and `repo.name` in `clusters/local/values.yaml` (`plan.md` §15: the registry holds only the host). `bootstrap.sh` derives `repo.url`. Lint: the owner literal only appears in `values.yaml`.
  - Verify: `make lint` green, and it fails with the owner placed in a test file. `make up` twice → no changes (root app spec identical). `make verify` green.

- [x] **T2b — Environment labels on metrics** (spec "Environments" 1, §5.1, D11, criterion 16)
  - `cluster.name: kruzer-local` in `clusters/local/values.yaml` (`env` already exists). `apps/templates/monitoring.yaml` injects both into the chart: `prometheusSpec.externalLabels` and a default scrape class with `replace` relabelings for `env` and `cluster`. Nothing hardcoded in `platform/monitoring/`. Lint: every `clusters/<env>/values.yaml` defines `env` and `cluster.name`.
  - Verify: new `make verify` check: `count(up) == count(up{env="local",cluster="kruzer-local"})`, and `/api/v1/status/config` shows the same `external_labels`. Changing `cluster.name` in a test render changes the rendered labels (lint render). Existing dashboards keep working. `make lint` green.

- [x] **T2c — Environment decisions in `docs/architecture.md`** (spec "Environments" 3, criterion 18)
  - Add an environments section to `docs/architecture.md` (in English, after T0):
    - the platform environments (`local`, `prod`, optional `staging`), each with its own cluster and Argo CD;
    - one Argo CD per cluster (pull-based) and why;
    - the observability topology (full stack in `local`; on AWS, lightweight collectors per cluster shipping to one central Grafana + Mimir + Loki + Tempo, first in the prod cluster), its benefits and per-environment access control (phase 4);
    - the `env`/`cluster` labels as the common convention for metrics, logs and traces;
    - the service promotion path from `plan.md` §6.1;
    - the note that environments Kruzer provides to services are a separate, later topic.

    Mark them as decided but not implemented, except the labels.
  - Verify: every decision in the spec's "Environments" section appears, with no contradiction to `plan.md` §6.1. `make lint` green (links and anchors).

## PR 1b — `kruzer-platform` · `phase-1/github-setup`

Split from PR 1 so the labels (T2b) reach the cluster sooner; Argo CD only applies `main`.

- [x] **T3 — Protect `main`** (§10, D1)
  - `scripts/protect-main.sh`, `make protect-main REPO=<name>`, `.githooks/pre-push` refusing `main`. Apply to `kruzer-platform` (public: rulesets are free). Repo settings: squash merge only, delete branch on merge.
  - Verify: `git push origin HEAD:main` from a test commit → rejected by GitHub (and by the hook). Running the script twice → one ruleset, unchanged. The required check names match the CI jobs.

- [x] **T4 — One-time GitHub setup and `make secret-load`** (§7)
  - `scripts/secret-load.sh` + `make secret-load NAME=<name> [FILE=...]` (allow-listed names → paths; value through stdin; never echoed). `docs/getting-started.md`: create, in the org, the OAuth App (callback `http://portal.<VM-IP>.nip.io/api/auth/github/handler/frame`, D3) and the GitHub App `kruzer-platform-app` (permissions from `plan.md` §7, installed on the org with all repositories), plus the classic `read:packages` PAT (D6); then load them. `make up` remembers the last VM IP and, when it changes, prints the callback URL to update (D3). `docs/secrets.md`: new paths.
  - Juank creates the Apps and the PAT and loads them (the only manual step of the phase, plus the D3 callback update when the VM IP changes).
  - Verify: each name lands in its path (key names checked, values compared by hash, never shown), and a copy exists in `~/.kruzer/secrets/<name>` (600). After deleting the path in OpenBao, `make up` re-seeds it from that copy. An unknown name is refused. `make secret-load ... | cat` and the shell history hold no value (grep). `make lint` green.

## PR 2 — `kruzer-platform` · `phase-1/data-and-registry`

- [x] **T5 — CloudNativePG operator** (§3, §11)
  - App `cloudnative-pg` (wave -1), `platform/cloudnative-pg/values.yaml`, CRD schemas for kubeconform. Pick and pin the Postgres 18.x image tag for T12.
  - Verify: CRDs installed, operator `Ready`, app `Synced`/`Healthy`. `make lint` validates a sample `Cluster`. New `make verify` check.

- [x] **T6 — Service secrets store and policy** (§2 D7)
  - Policy `external-secrets-services.hcl` (`services/*`, read), a separate OpenBao role for it, store `service-secrets` (namespaces labelled `kruzer.io/service`), and `platform-secrets` limited to namespaces without that label. `docs/secrets.md` documents `services/<service>/<name>`.
  - Verify: in a namespace labelled as a service, an ExternalSecret on `service-secrets` syncs and one on `platform-secrets` is rejected. `secrets-demo` and Grafana keep working. Both stores `Ready`.

- [x] **T7 — GHCR pull secret** (§2 D6)
  - App `registry-pull` (wave 1): `ClusterExternalSecret` → `ghcr-pull` (`kubernetes.io/dockerconfigjson`) in namespaces labelled `kruzer.io/registry-pull=true`, from the `read:packages` PAT (D6; T1 showed the App cannot pull).
  - Verify: a labelled test namespace gets the secret. A test pod pulls a private test image of the org (deleted afterwards). The secret's content is never printed (only its type and keys are checked).

## PR 3 — `kruzer-portal` · `phase-1/scaffold` (new repo)

- [x] **T8 — Create `kruzer-portal`**
  - **Public** repo `kruzer-platform/kruzer-portal`, hygiene first commit (`.gitignore`, `.gitleaks.toml`, `.githooks/{pre-commit,pre-push}`, `CLAUDE.md` adapted from `kruzer-platform`'s, `docs/architecture.md` pointer). Backstage `1.57.4` via `npx @backstage/create-app@0.9.4`, new backend system, Node 24 pinned. Remove the example plugins that are out of scope. `catalog-info.yaml`, `mkdocs.yml`, `docs/index.md`, `catalog/org.yaml`.
  - CI: gitleaks (full history), `yarn tsc`, `yarn lint:all`, `yarn test:all`. `make protect-main REPO=kruzer-portal`.
  - Verify: the four commands pass locally, `yarn start` serves the app on localhost, CI green, a direct push to `main` is rejected.

- [x] **T9 — Image and publishing**
  - Multi-stage `Dockerfile` (non-root, no secrets, mkdocs-techdocs-core pinned for TechDocs `runIn: local`), `app-config.production.yaml` (every secret is an env var reference). CI job: buildx `linux/arm64` + `linux/amd64` → `ghcr.io/<owner>/kruzer-portal:<sha>` on `main` only. PRs build without pushing.
  - Verify: the image is in GHCR with both platforms (`docker buildx imagetools inspect`) and the cluster can pull it with `ghcr-pull`. It runs as non-root. `docker history` and the image's env hold no secret values. CI green.

## PR 4 — `kruzer-platform` · `phase-1/portal-deploy`

- [x] **T10 — Portal secrets and Argo CD account** (§7, §8)
  - Seeds in `openbao-init.sh`: `platform/backstage/postgres` and `platform/backstage/mcp-token` (random, only if missing). Argo CD local account `backstage` (`apiKey`, `role:readonly`) in `platform/argocd/values.yaml`. `scripts/argocd-backstage-token.sh` (called by `bootstrap.sh`, idempotent, writes to OpenBao only if missing). Warning in `make up` when a provided secret is missing (§7).
  - Verify: paths exist (keys checked, values never shown). A second `make up` does not rotate anything (hash before/after). The token can read applications and cannot sync (API 403).

- [x] **T11 — `kruzer-platform` in the catalog**
  - `catalog-info.yaml` (Component, owner `group:platform`, system `kruzer`, techdocs-ref) and `mkdocs.yml` over `docs/`.
  - Verify: `mkdocs build --strict` locally (same pinned version as the image). `make lint` checks the `nav`.

- [x] **T12 — Backstage deployment** (§8, §11)
  - App `backstage` (wave 2): ExternalSecrets (OAuth, App, Postgres, MCP token, Argo CD token), CNPG `Cluster` `portal-db` (1 instance, 1 Gi local-path), chart `2.12.0` with the pinned image and `ghcr-pull`, Ingress `portal.<domain>`, service account + read-only `ClusterRole` for the Kubernetes plugin, URLs of Argo CD, Grafana and OpenBao from the domain. `make urls` shows the portal.
  - Verify: app `Synced`/`Healthy`, `/healthcheck` 200 through the ingress. Criterion 11: marker row → delete the Backstage pod → row still there. New `make verify` checks. The sign-in redirect check moves to T16: GitHub sign-in is configured in T14 (PR 5), and the image deployed here has no sign-in provider in production.

- [x] **T13 — Capacity** (§13)
  - Measure the VM at rest with the portal (`kubectl top nodes/pods`, `free -m` in the VM).
  - Verify: numbers recorded in `plan.md` §13 and in `docs/architecture.md` (capacity). If free memory drops under 1.5 GB, stop and ask.

## PR 5 — `kruzer-portal` · `phase-1/portal-features`

- [ ] **T14 — Sign-in, catalog and TechDocs** (§8)
  - GitHub auth provider + resolver, GitHub entity provider (or the fallback from T1), static locations (`org.yaml`, templates), TechDocs local builder, generator and publisher.
  - Verify (local `yarn start` against GitHub): sign-in as Juank works, and a user not in `org.yaml` is rejected. Unit tests green. After the platform bump (T16): criteria 2 and 3 in the cluster.

- [ ] **T15 — Kubernetes, Argo CD, home page and links** (§8)
  - Kubernetes plugin (in-cluster), Roadie Argo CD plugin (backend with the read-only token), home page with links, and the `kruzer-backend` catalog processor that adds the Argo CD and Grafana links. Unit tests for the processor.
  - Verify: unit tests green. In the cluster (after T16): the `kruzer-portal` entity shows its pods, its Argo CD status (`backstage` app) and working links.

## PR 6 — `kruzer-platform` · `phase-1/portal-bump-features`

- [ ] **T16 — Deploy the portal features** (D10)
  - Bump `components.backstage.image.tag` to the `kruzer-portal` merge SHA of PR 5. Add the catalog and TechDocs checks to `make verify`.
  - Verify: `make verify` green, including criteria 2, 3 and 11, and the sign-in check moved from T12 (`/api/auth/github/start` redirects to GitHub with the expected `redirect_uri`). Manual: sign in from the browser and open the TechDocs of both repos.

## PR 7 — `kruzer-portal` · `phase-1/go-template`

- [ ] **T17 — Skeleton of the Go service** (§9)
  - Everything in `templates/go-service/skeleton/` from §9, including the optional `/mcp` and `AGENTS.md`. Manifests as `deploy/base/` + `deploy/overlays/local/` (§6.1). The image tag lives only in the overlay. `AGENTS.md` explains the layout and that CI only bumps `overlays/local`. Pin Go, golangci-lint, the MCP SDK and the distroless digest.
  - Verify: rendered by hand once into a temp dir, `make verify`, `docker build` and `kustomize build deploy/overlays/local | kubeconform` pass, for both `withMcp` values. `deploy/base` holds no image tag.

- [ ] **T18 — Template test in CI** (§9, criterion 15)
  - `templates/go-service/test/` with the real `fetch:template` action, plus a CI job (matrix `withMcp`) that runs the generated project's checks, including the overlay checks (§9: `deploy/overlays/local` builds, no tag in `base`, `local` is the only overlay).
  - Verify: CI green. A deliberate break (a test that fails in the skeleton, an unrendered placeholder, and an image tag in `base`) turns the job red. Revert.

- [ ] **T19 — `template.yaml` and repo creation** (§7, §9, D2)
  - Parameters (including `visibility`, default `public`), steps with the built-in `publish:github` (App credentials, `repoVisibility`, topic `kruzer-service`), output. `imagePullSecrets: ghcr-pull` always (D6). `docs/templates/go-service.md` and the template description explain the visibility trade-off (§9). Template registered through the static location.
  - Verify: local dry run (`yarn start`, then the template editor's dry run) produces the expected tree for both visibilities. A real run from local `yarn start` creates a public repo in the org with the topic and green CI (deleted afterwards).

## PR 8 — `kruzer-platform` · `phase-1/service-delivery`

- [ ] **T20 — Argo CD credentials for the services' repos** (§7, D5)
  - App `argocd-github` (wave 1): ExternalSecret → `repo-creds` secret for `https://github.com/<owner>/` with the App.
  - Verify: `argocd repo` lists the credential template. A test Application on a **private** repo of the org (HTTPS URL) syncs, and `kruzer-platform` still syncs with the deploy key.

- [ ] **T21 — `services` ApplicationSet** (§6, D4)
  - App `services` (wave 3): AppProject `services` and ApplicationSet (SCM Provider generator, topic filter, `pathsExist: deploy/overlays/<env>` and `path: deploy/overlays/<env>` with `<env>` from the values (D12, §6.1), domain patch, namespace labels). Bump the portal image to PR 7's merge SHA (D10), so the template is live.
  - Verify: `make lint` renders and validates it, and a test render with `env: prod` points to `deploy/overlays/prod` (environment-aware, criterion 17). A test repo with the topic but **without** `deploy/overlays/local` produces no Application. The first service created from the **UI** (by hand, criterion 4) ends up with green CI, its image in GHCR, `Synced`/`Healthy`, and `/hello` answering through `<name>.<domain>`. In the catalog: pods, Argo CD status and links (criterion 5). Prometheus target `up`. A commit to that repo's `main` deploys the new SHA (criterion 6). A second service with `visibility: private` also deploys. Delete both services.

## PR 9 — `kruzer-portal` · `phase-1/mcp`

- [ ] **T22 — Platform MCP v1** (§8)
  - `plugins/kruzer-backend` actions `find_service`, `get_service_docs`, `get_deploy_status`, `list_templates` and `create_service` (dry run by default), with unit tests. `mcp-actions-backend` installed. `backend.actions.pluginSources: [kruzer]`, `namespacedToolNames: false`, server name, description and instructions. Static external access with `accessRestrictions`.
  - Verify: unit tests green (including "`create_service` without `dryRun: false` never creates anything" and "existing name → clear error"). Locally, `tools/list` returns exactly 5 tools.

## PR 10 — `kruzer-platform` · `phase-1/mcp-and-e2e`

- [ ] **T23 — MCP in the cluster and Claude Code** (§8, D8)
  - Bump the portal image (D10). `scripts/mcp-headers.sh` and `make mcp-setup`. Docs in `docs/operations.md` ("Use the platform MCP from Claude Code"). MCP checks in `make verify` (§12).
  - Verify: `make verify` green. From Claude Code: `find_service kruzer-portal` and `get_deploy_status backstage` answer. The token appears in no file under `~` other than the kubeconfig's cluster access (grep), and not in the terminal output.

- [ ] **T24 — `make verify-e2e` and final acceptance** (§12, D9, criteria 1–18)
  - `scripts/verify-e2e.sh` + `make verify-e2e`. Then `make down` → `make up` from scratch, with no manual step (the provided values are re-seeded from `~/.kruzer/secrets/`, §7) → `make verify` → `make verify-e2e` (and `VISIBILITY=private`). From Claude Code: `create_service` dry run, then real (criterion 8). Criterion 9: the scaffolder task list shows the UI task and the MCP task on the same template. Criterion 10: gitleaks over the full history of the 3 repos (including the generated one). Criterion 14: both repos in English, public in the org, rulesets active, every PR of the phase merged with CI green (`gh pr list --state merged`). Criterion 16: the labels check in `make verify`. Criterion 17: the e2e service has `deploy/base` + `deploy/overlays/local`, its Application path is the `local` overlay, and `plan.md` §6.1 documents the promotion to `prod`. Criterion 18: `docs/architecture.md` has the environments section (T2c).
  - Verify: a criteria table with results in this file (as phase 0 T19). Deviations in `plan.md` §15. Phase status and capacity updated in `docs/architecture.md`.
