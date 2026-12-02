# Secrets

Values **never** go through Git or a chat. Services only read normal Kubernetes `Secret`s; they do not talk to the backend.

## Flow

```
backend                     ClusterSecretStore        ExternalSecret            Secret
(OpenBao locally,     →     platform-secrets    →     (in Git, references   →   (Kubernetes)
 AWS Secrets Manager        service-secrets            only)
 on EKS)
```

- There are two `ClusterSecretStore`s on the same backend. No `ExternalSecret` names the backend: migrating to AWS Secrets Manager changes the stores and touches no service.

  | Store | Usable from | Reads |
  |---|---|---|
  | **`platform-secrets`** | namespaces **without** the `kruzer.io/service` label (the platform) | `platform/*` |
  | **`service-secrets`** | namespaces **with** the `kruzer.io/service` label (the services) | `services/*` |

- **A service can never read a platform secret.** The store's namespace condition stops it in the cluster, and in the backend each store logs in with its own role, whose policy only covers its own paths (policies in [`platform/openbao/policies/`](../platform/openbao/policies/)). `make verify` checks both directions with a throwaway service namespace.
- External Secrets logs into OpenBao with its own service account (Kubernetes auth), without static credentials.

## Path convention

| For | Path in the backend |
|---|---|
| Platform components | `platform/<namespace>/<name>` (through `platform-secrets`) |
| Services | `services/<service>/<name>` (through `service-secrets`) |

The same paths are used in OpenBao and in AWS Secrets Manager.

## Using a secret from a component

Add an `ExternalSecret` in Git that references the store and the path. Working example: [`platform/secrets-demo/external-secret.yaml`](../platform/secrets-demo/external-secret.yaml).

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: example
  namespace: kruzer-demo
spec:
  refreshInterval: 1m
  secretStoreRef:
    kind: ClusterSecretStore
    name: platform-secrets
  target:
    name: example
  data:
    - secretKey: message
      remoteRef:
        key: platform/demo/example
        property: message
```

## Writing a value in OpenBao (local)

- **UI:** `http://bao.<IP>.nip.io/ui/`, with the root token that `make openbao-token` copies.
- **CLI:** inside the pod, passing the token and the value through stdin, so they do not end up in the shell history or the process list. First line, the token; then, the value:

```sh
export KUBECONFIG=~/.kruzer/local/kubeconfig
{ jq -r .root_token ~/.kruzer/local/openbao-init.json; printf '%s' "<value>"; } \
  | kubectl -n openbao exec -i openbao-0 -- sh -c \
    'read -r BAO_TOKEN; export BAO_TOKEN; bao kv put -mount=secret platform/<namespace>/<name> <key>=-'
```

External Secrets brings it into the `Secret` on the `ExternalSecret`'s next refresh.

## Secrets created by `make up`

Only if they do not exist yet; it never overwrites a value:

| Path | Content |
|---|---|
| `platform/monitoring/grafana-admin` | User and random password of the Grafana admin |
| `platform/demo/example` | Non-sensitive example value (`make verify` rewrites it to test the flow) |

## Values loaded with `make secret-load`

Values that cannot be generated (they come from GitHub) are loaded by hand, once, with `make secret-load NAME=<name> [FILE=<path>]`. The value comes from the file or from a hidden prompt, is never printed, and goes only to these paths (the list lives in `PROVIDED_SECRETS`, in [`scripts/lib.sh`](../scripts/lib.sh)):

| Name | Path in the backend | Key | What it is |
|---|---|---|---|
| `github-app-key` | `platform/backstage/github-app`, `platform/argocd/github-app` | `private-key` | Private key of the GitHub App |
| `github-oauth-client-secret` | `platform/backstage/github-oauth` | `client-secret` | Client secret of the OAuth App (portal sign-in) |
| `ghcr-pull-token` | `platform/registry/ghcr-pull`, `services/shared/ghcr-pull` | `token` | Classic token with only `read:packages`, to pull images from GHCR. Two paths, one per store: every namespace labelled `kruzer.io/registry-pull=true` gets it as the `ghcr-pull` Secret |

A copy of each value stays in `~/.kruzer/secrets/<name>` (`600`, outside the repo). `make down` keeps that folder and `make up` re-seeds any missing path from it. To rotate a value, load it again with the same command. How to create them: [Getting started](getting-started.md#one-time-github-setup-from-phase-1).

Grafana only reads the admin password on its first start. If it is changed in OpenBao, the Grafana pod has to be restarted.

## Rules

- Agents can ask for a secret to exist, but never see or load its value.
- If a secret leaks: rotate it immediately. Removing it from the history is not enough.

Full rules in [`CLAUDE.md`](../CLAUDE.md).
