# Troubleshooting

Always the first step: `make verify`. Each ✘ tells you which component to look at.

## `*.nip.io` names do not resolve

Some routers block DNS answers that point to private IPs (DNS rebinding protection). `make dns-check` detects it. One-time fix on macOS (it only affects `*.nip.io`):

```sh
sudo mkdir -p /etc/resolver && echo 'nameserver 1.1.1.1' | sudo tee /etc/resolver/nip.io
```

## An app stays `Progressing` or `Degraded`

- **`openbao` `Progressing`:** it is sealed → `make unseal`. See [Operations](operations.md#openbao-unseal-and-restarts).
- **`secrets-demo` or `monitoring` `Degraded` after a restart:** External Secrets has not resynced yet. If OpenBao was sealed, `make unseal` unseals it and forces the resync. If it was already unsealed, External Secrets retries on its own (it can take a few minutes).
- **Other cases:** `kubectl -n argocd get applications` and the Argo CD UI show the resource and the error.

## I changed something in Git and it is not applied

Argo CD polls Git every 2-3 minutes. If the root app does not move to the new commit, check that the push reached `main` and that `make verify` shows "Argo CD reads the repo".

## Argo CD broke because of invalid values

If Argo CD cannot sync itself:

1. Fix the values, commit and push.
2. `FORCE=1 make platform-up` reinstalls it from the repo.

`make lint` renders the values before the commit to prevent it.

## The VM IP changed

`make up` updates the contract and every hostname. If `kubectl` fails because of the API certificate (generated with the old IP): `make down && make up`.

## Not enough memory

The VM uses 10 GB ([`clusters/local/infra.yaml`](../clusters/local/infra.yaml)). You can try with less when creating it (`make up VM_MEMORY=8G`), but the next phases will need more. Avoid running other large VMs at the same time (`multipass list`).

## The deploy key

- If `make up` says the key has write access: delete it on GitHub (Settings → Deploy keys) and run again.
- Without an authenticated `gh`, `make up` prints the **public** key so you can register it by hand.

## The VM does not start or RKE2 does not answer

```sh
multipass list
multipass exec kruzer -- sudo journalctl -u rke2-server --no-pager | tail -50
```

As a last resort: `make down && make up`. The platform's state is in Git and is recreated on its own. OpenBao's data (secrets loaded by hand) is lost.
