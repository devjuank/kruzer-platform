# Phase 0 — Tasks

They run in order, one at a time. **Closing each task** (from T9 on):

1. Implement it, and add the task's checks to `scripts/verify.sh` (manual checks become repeatable).
2. `make lint` green (gitleaks is run by the hook on commit).
3. Commit (Conventional Commits) and push. If the task touches the cluster: `make verify` green after Argo CD syncs. `wait-apps.sh` waits for the root app to be on the latest commit.
4. **CI green** on GitHub (`gh run watch`). A task with red CI is not done.
5. Check `git status --ignored`: if the task generates new files that must not be committed, add them to `.gitignore`.
6. Mark `[x]`.

Tasks T1-T8 were closed before this process. Their checks were added to `verify.sh`, and the broken CI of T7-T8 (macOS `mktemp`) was fixed in `9f9fc21`.

References: `plan.md` §N. CNI decided: Cilium (D9).

---

## Repo base

- [x] **T1 — Repo hygiene and first commit** (§11)
  - `.gitignore`, `.gitleaks.toml`, `.githooks/pre-commit` (enabled with `git config core.hooksPath .githooks`; from T2, with `make hooks`). First commit with `CLAUDE.md`, `docs/` and `specs/`.
  - Verify: `git check-ignore` confirms that `kubeconfig`, `.env`, `x.pem`, `x.key`, `x.tfstate` and `.DS_Store` are ignored. `gitleaks git` → no findings. A test commit with a fake secret is blocked by the hook (discarded).

- [x] **T2 — Per-environment config and Makefile skeleton** (§1, §5, §6)
  - `clusters/local/infra.yaml`, `clusters/local/values.yaml`, `scripts/lib.sh` and a Makefile with `help`, `check-tools`, `hooks`, `config` and the dispatch by `ENV` to `infra/<provider>/`.
  - Verify: `make help` lists the targets. `make config ENV=local` shows the resolved config. `make infra-up ENV=eks` fails with "provider not implemented". `make check-tools` passes or says what is missing.

- [x] **T3 — Lint and CI** (§11)
  - `scripts/lint.sh` (YAML, shellcheck, pinned versions, portability check; chart rendering is added in each task), `make lint` and `.github/workflows/ci.yml`.
  - Verify: `make lint` passes. A test `latest` makes it fail, as does a test `helm.cattle.io` in `platform/`. After the push, CI is green.

## Infra layer (local RKE2)

- [x] **T4 — Confirm versions against EKS** (§3, §10)
  - Check which Kubernetes minor versions EKS supports today and adjust `rke2.version` if needed. Confirm the RKE2 option to disable the bundled Traefik. Record the result in `plan.md`.
  - Verify: `plan.md` §3 updated, with the source.

- [x] **T5 — `infra/rke2-local`: VM + RKE2 + contract** (§1, §6)
  - `cloud-init.yaml` (pinned RKE2, bundled Traefik disabled, CNI per D9), `up.sh`, `down.sh` and the targets `infra-up`, `infra-down` and `status`.
  - Verify: node `Ready` with the pinned version. There are **no** `rke2-traefik` pods. Pods of the chosen CNI `Running`. `~/.kruzer/local/kubeconfig` (600) and `~/.kruzer/local/cluster.yaml` with `domain` and `ingressIP` exist. A second `infra-up` does nothing. `multipass stop kruzer && make infra-up` starts it again.

## Platform layer

- [x] **T6 — Deploy key** (§6, D7)
  - Deploy key step in `bootstrap/bootstrap.sh`.
  - Verify: `~/.kruzer/deploy-key` (600). `gh repo deploy-key list` shows it as read-only. A second run does not duplicate it. The private key appears in no output.

- [x] **T7 — Argo CD bootstrap and root app** (§6, §7)
  - `platform/argocd/values.yaml` (with the `Application` health check), `bootstrap/root-app.yaml`, the `apps/` chart (`project.yaml` and `argocd.yaml` with the common values + overrides pattern) and the `platform-up` target (up to this step for now).
  - Verify: apps `root` and `argocd` `Synced`/`Healthy`. Argo CD reads the repo over SSH. `bootstrap.sh` uses nothing from Multipass (only the contract). Two runs in a row do not fail. **Criterion 5**: a commit that changes `platform/argocd/values.yaml` → applied on its own.

- [x] **T8 — Upstream Traefik** (§9, D8)
  - `platform/traefik/values.yaml`, `clusters/local/overrides/traefik.yaml` (hostPort, `ingressEndpoint.ip`) and the `traefik` app. Argo CD Ingress at `argocd.<domain>`.
  - Verify: `kubectl get ingress -A` shows the IP in ADDRESS. `http://argocd.<IP>.nip.io` → 200. App `Synced`/`Healthy`. `make dns-check` works.

- [x] **T9 — Local StorageClass** (D3)
  - App `local-path` (`enabled` only locally).
  - Verify: `local-path (default)` in `kubectl get storageclass`. App `Synced`/`Healthy`.

- [x] **T10 — OpenBao (deploy)** (§8)
  - `platform/openbao/values.yaml`, local override and the `openbao` app (wave -2).
  - Verify: PVC `Bound`. Pod `Running` and `0/1 Ready` (sealed, expected). App `Progressing`, not `Degraded`. Done: `make verify` stays ✘ only on "every app Healthy" until the unseal in T11 (expected).

- [x] **T11 — OpenBao init, unseal and configuration** (§8, D4, D5)
  - `scripts/openbao-init.sh`, policy in Git, step in `platform-up` and the `unseal` target.
  - Verify: OpenBao `Ready` and the app `Healthy`. `~/.kruzer/local/openbao-init.json` (600). The output contains no keys or tokens (grep). A second run changes nothing. `multipass restart kruzer` → `make unseal` → `Ready`. KV v2, Kubernetes auth, the policy, the role and the seed paths exist (without showing values).

- [x] **T12 — External Secrets Operator** (§8)
  - `platform/external-secrets/values.yaml` and app (wave -1).
  - Verify: CRDs installed. Pods `Ready`. App `Synced`/`Healthy`.

- [x] **T13 — Neutral `ClusterSecretStore`** (§8)
  - Local chart `platform/secret-stores/` (provider from `backend`; only `openbao` is implemented in this phase), local override and app (wave 0).
  - Verify: `kubectl get clustersecretstore platform-secrets` → `Ready=True`. `helm template` with `backend: aws-secrets-manager` fails with "backend not implemented" (not half-written). App `Healthy`. Note: `Ready` (store validated) does not prove on its own that ESO logs into OpenBao; the end-to-end proof is T14.

- [x] **T14 — External Secrets example** (§8, criterion 7)
  - `platform/secrets-demo/` (namespace `kruzer-demo`, `ExternalSecret` against `platform-secrets`, 1m refresh) and app (wave 1).
  - Verify: the Secret `kruzer-demo/example` exists. A new value in OpenBao shows up in less than 2 min (hash comparison).

- [x] **T15 — kube-prometheus-stack and Grafana with External Secrets** (§9, criteria 6 and 8)
  - `platform/monitoring/values.yaml`, local override (no persistence, 1 day of retention), the `grafana-admin` `ExternalSecret` and app (wave 1).
  - Verify: login at `http://grafana.<IP>.nip.io` (password with `make grafana-password`, to the clipboard). Dashboards with data. Prometheus and Alertmanager through the ingress. **Criterion 6**: a commit that changes a Grafana value → visible through the API without running commands.

## End to end

- [x] **T16 — Complete `make up` / `make down`** (§6)
  - `make up`, `make down` and `make verify` exist since T8 (brought forward) and grow with each task. Here they are completed: OpenBao step in `make up`, `make argocd-password` and `make grafana-password` (pbcopy), and `urls` with every UI.
  - Verify: `make up` twice in a row with no errors or changes (**criterion 3**). With the VM stopped, `make up` starts it, unseals and leaves everything `Healthy`. `make platform-up` alone (with the infra already up) also works.

- [x] **T17 — Review of `make verify`** (§12)
  - `scripts/verify.sh` already exists and covers every task. Here it is checked that it covers every measurable acceptance criterion and that it also detects failures.
  - Verify: all ✔. Negative tests: delete a resource Argo CD does not repair (for example, the repo Secret) → ✘, and `make up` repairs it → ✔. Scale a deployment to 0 → Argo CD restores it (self-heal) and `verify` stays ✔.
  - Result:
    - Criterion → check map in the header of `verify.sh`. Criteria 1, 2, 3 and 12 are process tests (T16, T19).
    - New checks: automatic sync (prune + self-heal) on every app (criteria 5 and 6); gitleaks over the history and green CI on the commit Argo CD runs (criterion 9); sensitive material outside the repo with 600 permissions and nothing sensitive tracked (criterion 10); running images with a pinned tag (criterion 11).
    - Negative "seal OpenBao" → 11 ✘ in cascade. **It found a bug**: after the unseal, ESO stayed in exponential backoff (up to ~16 min) and `secrets-demo` stayed `Degraded`. Fix: `openbao-init.sh`, after an unseal, waits for the store and asks for an immediate resync (ESO's `force-sync` annotation).

- [x] **T18 — README** (spec §6)
  - Requirements, the two layers and their commands (`up`, `down`, `infra-*`, `platform-*`), unseal and VM restart, URLs and credentials (without printing them), structure, how to change the config, how a new environment would be added (EKS: which files to create) and troubleshooting (nip.io, sealed OpenBao, IP change, memory).
  - Verify: Juank reviews it. Tested in T19 following only the README. Done: commands, links and env overrides checked (for example, `make up VM_MEMORY=8G` reaches the script); Juank's review and the T19 test pending.

- [x] **T18b — Topic documentation** (Juank's request: more phases are coming and the README was going to grow)
  - A short and stable `README.md` (what it is, requirements, 5 commands, documentation map). The details go in `docs/`: `getting-started.md`, `operations.md`, `configuration.md`, `secrets.md` and `troubleshooting.md`. Each phase adds or extends a document instead of growing the README. Ready for TechDocs (Backstage, phase 1): only an `mkdocs.yml` will be missing.
  - `make lint` checks that the relative links of every `.md` (files and anchors) exist.
  - Verify: the 16 topics of the previous README are in the new documents. The CLI command in `docs/secrets.md`, exactly as written, writes a value and reaches the Secret. The lint detects a broken link and a missing anchor in a test file.

- [x] **T19 — Final acceptance** (criteria 1-12)
  - `make down` → `make up` from scratch following the README → `make verify`.
  - Verify: criteria 1-4 and 7-8 through `verify` and the Argo CD UI. Criterion 2 through the down/up cycle. Criterion 9: gitleaks over the whole history and green CI. Criterion 10: `grep` of the repo without sensitive values. Criterion 11: version lint. Criterion 12: the README was enough. Update `plan.md` with the deviations found.
  - Result (2026-12-01):

    | # | Criterion | Result |
    |---|---|---|
    | 1 | `make up` from scratch without manual steps | ✔ 8 min 51 s, new VM with another IP (`.6`), automatic unseal |
    | 2 | `make down` destroys and `make up` recreates | ✔ VM and cluster material deleted (deploy key kept), fully recreated |
    | 3 | `make up` idempotent | ✔ snapshot before/after a second `make up`: no differences |
    | 4 | Every app `Synced`/`Healthy` | ✔ 9 apps (`verify`) |
    | 5 | Argo CD manages itself | ✔ `verify` (owner of its resources, automatic sync); real change tested in T7 (132 s) |
    | 6 | A change in Git is reflected on its own | ✔ `verify` (Grafana runs the value from Git, automatic sync on every app); real change tested in T15 (197 s) |
    | 7 | External Secrets example | ✔ `verify`: new value in OpenBao → Secret (hash comparison) |
    | 8 | Grafana through ingress, login, dashboards with data | ✔ `verify` |
    | 9 | gitleaks clean and CI green | ✔ 37 commits without findings; CI green on `8f5a82a` |
    | 10 | Nothing sensitive in the repo | ✔ root token, unseal key, Grafana and Argo CD passwords, deploy key and the kubeconfig key: 0 matches in the tree and in the whole history |
    | 11 | Versions pinned | ✔ `lint` (sources and 16 rendered images) and `verify` (running images) |
    | 12 | The README is enough | ✔ with a caveat: only the README was followed (`check-tools`, `hooks`, `up`, `verify`), but on the same machine, with the tools and `gh auth` already configured. A test with another person or on a clean machine is still missing |

  - Finding in T19: the OpenBao policy check failed at random (`grep -q` + `pipefail` → SIGPIPE). Fixed in every check; 3 runs of `verify` in a row with 55 ✔.
