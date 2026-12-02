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

## One-time GitHub setup (from phase 1)

The portal and Argo CD need three things in the GitHub organization (`github.owner` in [`clusters/local/values.yaml`](../clusters/local/values.yaml)). They are created once, by hand: GitHub has no API for them. Identifiers (IDs) are not secret and go in `values.yaml`; the three secret values go into OpenBao with `make secret-load`, which never prints them.

### 1. GitHub App (`kruzer-platform-app`)

Kruzer's own identity on GitHub: Backstage reads the catalog and docs and creates the service repos with it, and Argo CD reads the service repos.

1. `https://github.com/organizations/<owner>/settings/apps/new`:
   - Homepage URL: `https://github.com/<owner>`. Callback URL: empty. "Request user authorization (OAuth) during installation" and "Device Flow": off.
   - Webhook → Active: **off**.
   - Repository permissions: **Administration** read and write, **Contents** read and write, **Workflows** read and write, **Metadata** read-only (automatic), **Packages** read-only. Everything else, including organization and account permissions: no access.
   - Where can this GitHub App be installed: **Only on this account**.
2. On the App's page: note the **App ID**. Do not generate a client secret.
3. **Private keys → Generate a private key.** Move the downloaded `.pem` out of `Downloads` right away:
   ```sh
   mkdir -p ~/.kruzer/secrets && chmod 700 ~/.kruzer/secrets
   mv ~/Downloads/<app-name>.*.private-key.pem ~/.kruzer/secrets/github-app.pem
   chmod 600 ~/.kruzer/secrets/github-app.pem
   ```
4. **Install App** → the organization → **All repositories** (it must see the repos created later). The installation URL ends in the **installation ID**.
5. Put the App name, App ID and installation ID in `github.app` in `clusters/local/values.yaml`.

### 2. OAuth App (portal sign-in)

`https://github.com/organizations/<owner>/settings/applications/new`:
- Application name: `Kruzer Portal (local)`. Homepage URL: `https://github.com/<owner>`.
- Authorization callback URL: `http://portal.<VM-IP>.nip.io/api/auth/github/handler/frame` (`make urls` prints it). It contains the VM IP: when the VM is recreated with a new IP, `make up` says so and prints the new URL to paste ([Operations](operations.md#github-sign-in-callback-after-an-ip-change)).
- Device Flow: off.

Note the **Client ID** and put it in `github.oauthClientId` in `values.yaml`. Then **Generate a new client secret** and load it right away (next section): GitHub shows it only once.

### 3. Token to pull images (`read:packages`)

GHCR creates every image of the organization as private, so the cluster pulls with a token. `https://github.com/settings/tokens/new` (classic token): note `kruzer ghcr pull`, an expiration date, and **only** the `read:packages` scope.

### Load the secret values

With the environment up (`make up`):

```sh
make secret-load NAME=github-app-key FILE=~/.kruzer/secrets/github-app.pem
make secret-load NAME=github-oauth-client-secret    # paste it at the hidden prompt
make secret-load NAME=ghcr-pull-token               # paste it at the hidden prompt
```

Each value goes to its fixed OpenBao path ([Secrets](secrets.md#values-loaded-with-make-secret-load)) and a copy stays in `~/.kruzer/secrets/<name>` (`600`, outside the repo). `make up` re-seeds from those copies after `make down`, so this is done once. Until a value is loaded, `make up` lists it with the command to run.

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
