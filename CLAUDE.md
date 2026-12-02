# kruzer-platform

Repository of the **Kruzer** platform, an AI software factory: people and AI agents build, deploy and operate software through the same path. People hold the helm; agents execute.

This repo is the **declarative definition of the deployed platform**: it creates the cluster, installs Argo CD and, from there, Argo CD deploys everything else from this repo (GitOps).

- Architecture and decisions: `docs/architecture.md`. Read it before proposing any design.
- Work is done in phases: `specs/phase-N/spec.md` (what and why), `plan.md` (how) and `tasks.md` (steps).
- **Scope**: `docs/architecture.md` describes every phase. **Implement only the phase of the current spec.** Future phases are context: use them to avoid closing doors (for example, a folder structure where Backstage or LiteLLM fit later), but do not add anything that belongs to another phase. If something seems worth bringing forward, propose it in the plan and wait for approval.

## How we work (lightweight SDD)

1. For each phase, read `spec.md` and `docs/architecture.md`.
2. Propose `plan.md` (technical design, folder structure, versions and decisions with their rationale) and `tasks.md` (small tasks, each with how to verify it). **Do not implement anything until the plan is approved.**
3. Execute one task at a time: implement → verify → commit. Mark the task as done in `tasks.md`.
4. **If an architecture decision comes up that is not in the spec or in `docs/architecture.md`, stop and ask.** Do not decide it on your own.
5. If the spec and reality clash (for example, a tool does not behave as expected), document it in `plan.md` and ask before changing approach.

## Git workflow

- **`main` is protected** (ruleset, `make protect-main`): no direct pushes; changes land through pull requests with CI green.
- **Who merges, by risk**:
  - **Claude may squash-merge its own PR** once CI is green, **only if every changed file is documentation**: `docs/**`, `specs/**` or another `*.md` file, **except `CLAUDE.md` and `AGENTS.md`** (they define the rules). Check the list with `gh pr diff <n> --name-only` right before merging.
  - **Juank merges everything else**: anything Argo CD applies (`apps/`, `platform/`, `clusters/`, `bootstrap/`), scripts, the Makefile, CI, hooks, security configuration (`.gitleaks.toml`, `.gitignore`) and the rules. A PR that mixes both is Juank's.
- **One branch and one PR per group of related tasks** (not per task). Branch names: `phase-N/<short-topic>`.
- **Squash merge**, so `main` keeps one commit per PR.
- Argo CD only applies what is on `main`. Prefer small PRs merged often so changes can be tested in the cluster. Temporarily pointing the local environment at a branch is allowed for large changes, but it must be reverted to `main` before the PR is merged.
- Commits follow Conventional Commits (`feat:`, `fix:`, `chore:`, `docs:`).

## Technical principles

- **GitOps**: no change to the cluster outside Git. The Makefile only creates the cluster and bootstraps Argo CD; everything else is an Argo CD app.
- **Declarative and idempotent**: running `make up` twice breaks nothing.
- **Pinned versions** (charts, images, binaries). Never `latest`.
- **Configuration in one place**: repo owner, domain, registry and VM resources live in a configuration file or Makefile variables, never repeated or hardcoded.
- **Open source and self-hosted first.**
- **Language: everything in English** — code, names, comments, commits, PRs, docs and specs.

## Security rules (mandatory, no exceptions)

The repo is public: the history must stay clean, and nothing sensitive may ever be committed.

1. **Never write secret values** in files, commits, PRs, issues or messages. Configuration only holds references; values arrive through External Secrets from the secrets backend.
2. **`.gitignore` from the first commit**: `.env*`, kubeconfigs, keys (`*.pem`, `*.key`), `*.tfstate*` and any local credentials file.
3. **gitleaks** as a pre-commit hook and as a CI job on every PR. If gitleaks fails, nothing is committed.
4. **Never print secrets** in scripts or in CI.
5. **Images without secrets inside**: secrets are injected at runtime.
6. **CI on GitHub-hosted runners** (not self-hosted). Do not use `pull_request_target`.
7. Sensitive bootstrap material (OpenBao unseal keys and root token, kubeconfig, deploy key) is stored **outside the repo** (in `~/.kruzer/`) and is never logged.
8. If a secret leaks: report it immediately so it can be rotated. Removing it from history is not enough.

## Verification

Before considering a task done:
- `make lint`: YAML valid, manifests and charts render and pass kubeconform, scripts pass shellcheck, versions pinned, portability check passes.
- gitleaks finds nothing.
- If the task touches the cluster: `make verify` passes and all Argo CD apps are `Synced` and `Healthy`.
- CI is green on the PR.
