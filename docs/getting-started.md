# Primeros pasos

## Requisitos

- Mac con Apple Silicon y **16 GB de RAM o más**. La VM usa 10 GB (configurable en [`clusters/local/infra.yaml`](../clusters/local/infra.yaml)).
- Acceso SSH a GitHub con tu usuario, y este repo clonado por SSH.
- Herramientas:

```sh
brew install --cask multipass
brew install kubectl helm yq jq gh gitleaks kubeconform shellcheck
gh auth login          # para registrar la deploy key del repo
```

`make check-tools` confirma que estén todas.

## Levantar el entorno

```sh
make hooks
make up
```

La primera vez tarda unos 10 minutos. `make up`:

1. Crea la VM con RKE2 (capa de infra).
2. Genera la deploy key de solo lectura y la registra en GitHub.
3. Instala Argo CD y aplica la app raíz. Desde ahí, Argo CD deploya el resto desde Git.
4. Inicializa y abre OpenBao, y carga los secrets iniciales.
5. Espera a que todas las apps estén `Synced` y `Healthy`, y muestra las URLs.

Correrlo de nuevo no cambia nada. Si la VM estaba apagada, la prende y hace el unseal de OpenBao.

## Comprobar que todo funciona

```sh
make verify
```

Corre unos 55 checks contra el entorno y termina en `verify OK`. Si algo da ✘, ver [Troubleshooting](troubleshooting.md).

Después:

- `make urls` muestra las URLs de Argo CD, Grafana, Prometheus, Alertmanager y OpenBao.
- `make argocd-password` y `make grafana-password` copian la contraseña al portapapeles.

Más en [Operación](operations.md).

## Usar kubectl

```sh
export KUBECONFIG=~/.kruzer/local/kubeconfig
kubectl -n argocd get applications
```

Para cambiar algo del clúster no se usa `kubectl apply`: se cambia el repo. Ver [Configuración](configuration.md).

## Destruir el entorno

```sh
make down
```

Borra la VM y el material local de ese clúster. La deploy key se conserva para el próximo `make up`.
