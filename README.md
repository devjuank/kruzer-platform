# kruzer-platform

Declarative definition of the **Kruzer** platform (AI software factory). This repo creates the cluster, installs Argo CD and, from there, **Argo CD deploys everything else from Git** (GitOps).

## Requirements

A Mac with Apple Silicon and 16 GB of RAM or more:

```sh
brew install --cask multipass
brew install kubectl helm yq jq gh gitleaks kubeconform shellcheck
gh auth login
```

Details in [Getting started](docs/getting-started.md).

## Quick start

```sh
make hooks      # once per clone: gitleaks as a pre-commit hook
make up         # creates or starts everything (idempotent)
make verify     # acceptance checks (✔/✘)
make urls       # URLs of the UIs
make down       # destroys the environment
```

`make help` lists every command.

## Documentation

| Document | What for |
|---|---|
| [Getting started](docs/getting-started.md) | Requirements, first `make up` and how to check that everything works |
| [Operations](docs/operations.md) | Commands, URLs and credentials, unseal and restarts, local sensitive material |
| [Configuration](docs/configuration.md) | How it is built (two layers), where to change each thing, how to add an environment |
| [Secrets](docs/secrets.md) | OpenBao → External Secrets → Secret flow, path convention |
| [Troubleshooting](docs/troubleshooting.md) | Known problems and their fix |
| [Architecture](docs/architecture.md) | Kruzer's vision and decision record |
| [Phases](specs/) | `spec.md`, `plan.md` and `tasks.md` of each phase |

## Rules

The working and security rules are in [`CLAUDE.md`](CLAUDE.md) and apply to people and agents. The essentials: every change to the cluster goes through Git, and no secret value is written in files, commits or messages.

## License

No license is granted yet: all rights reserved. The code is public for reference.
