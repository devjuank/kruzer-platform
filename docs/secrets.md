# Secrets

Values **never** go through Git or a chat. Services only read normal Kubernetes `Secret`s; they do not talk to the backend.

## Flow

```
backend                     ClusterSecretStore        ExternalSecret            Secret
(OpenBao locally,     →     platform-secrets    →     (in Git, per service) →   (Kubernetes)
 AWS Secrets Manager                                   references only
 on EKS)
```

- There is a single `ClusterSecretStore`, called **`platform-secrets`**. No `ExternalSecret` names the backend: migrating to AWS Secrets Manager changes the store and touches no service.
- External Secrets logs into OpenBao with its own service account (Kubernetes auth), without static credentials, and can only read `platform/*` (policy in [`platform/openbao/policies/`](../platform/openbao/policies/)).

## Path convention

| For | Path in the backend |
|---|---|
| Platform components | `platform/<namespace>/<name>` |
| Services (next phases) | `services/<service>/<name>` |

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

Grafana only reads the admin password on its first start. If it is changed in OpenBao, the Grafana pod has to be restarted.

## Rules

- Agents can ask for a secret to exist, but never see or load its value.
- If a secret leaks: rotate it immediately. Removing it from the history is not enough.

Full rules in [`CLAUDE.md`](../CLAUDE.md).
