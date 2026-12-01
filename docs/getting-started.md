# Getting started

## Requirements

- A Mac with Apple Silicon and **16 GB of RAM or more**. The VM uses 10 GB (configurable in [`clusters/local/infra.yaml`](../clusters/local/infra.yaml)).
- SSH access to GitHub with your user, and this repo cloned over SSH.
- Tools:

```sh
brew install --cask multipass
brew install kubectl helm yq jq gh gitleaks kubeconform shellcheck
gh auth login          # to register the repo's deploy key
```

`make check-tools` confirms they are all there.

## Bring up the environment

```sh
make hooks
make up
```

The first time takes about 10 minutes. `make up`:

1. Creates the VM with RKE2 (infra layer).
2. Generates the read-only deploy key and registers it on GitHub.
3. Installs Argo CD and applies the root app. From there, Argo CD deploys the rest from Git.
4. Initializes and unseals OpenBao, and loads the initial secrets.
5. Waits until every app is `Synced` and `Healthy`, and shows the URLs.

Running it again changes nothing. If the VM was stopped, it starts it and unseals OpenBao.

## Check that everything works

```sh
make verify
```

It runs about 55 checks against the environment and ends with `verify OK`. If something shows ✘, see [Troubleshooting](troubleshooting.md).

Then:

- `make urls` shows the URLs of Argo CD, Grafana, Prometheus, Alertmanager and OpenBao.
- `make argocd-password` and `make grafana-password` copy the password to the clipboard.

More in [Operations](operations.md).

## Use kubectl

```sh
export KUBECONFIG=~/.kruzer/local/kubeconfig
kubectl -n argocd get applications
```

To change something in the cluster you do not use `kubectl apply`: you change the repo. See [Configuration](configuration.md).

## Destroy the environment

```sh
make down
```

It deletes the VM and the local material of that cluster. The deploy key is kept for the next `make up`.
