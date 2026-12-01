# kruzer-platform

Definición declarativa de la plataforma **Kruzer** (AI software factory). Este repo crea el clúster, instala Argo CD y, desde ahí, **Argo CD deploya todo lo demás desde Git** (GitOps).

- Arquitectura y decisiones: [`docs/architecture.md`](docs/architecture.md)
- Fase actual: [`specs/fase-0/`](specs/fase-0/) (`spec.md`, `plan.md`, `tasks.md`)

## Qué levanta

| Componente | Para qué | Versión |
|---|---|---|
| RKE2 + Cilium | Kubernetes de un nodo en una VM local (Multipass) | RKE2 `v1.36.6+rke2r2` |
| Argo CD | GitOps: aplica este repo y se gestiona a sí mismo | chart `10.20.2` (v3.6.3) |
| Traefik | Ingress (el mismo en todos los entornos) | chart `42.4.3` |
| local-path-provisioner | Volúmenes en el disco del nodo (solo local) | `v0.0.37` |
| OpenBao | Backend de secrets (solo local; en EKS será AWS Secrets Manager) | chart `0.30.8` (v2.7.3) |
| External Secrets Operator | Lleva los secrets del backend a Secrets de Kubernetes | chart `2.15.0` |
| kube-prometheus-stack | Prometheus, Grafana y Alertmanager | chart `94.3.0` |

Todas las versiones están fijadas en [`clusters/local/`](clusters/local/).

## Requisitos

Mac con Apple Silicon y **16 GB de RAM o más** (la VM usa 10 GB). Herramientas:

```sh
brew install --cask multipass
brew install kubectl helm yq jq gh gitleaks kubeconform shellcheck
gh auth login          # para registrar la deploy key del repo
```

También hace falta acceso SSH a GitHub con tu usuario (`git clone` por SSH), y el repo clonado.

## Uso rápido

```sh
make hooks      # una vez por clon: gitleaks como hook de pre-commit
make up         # crea o prende todo (≈ 10 min la primera vez, ≈ 2 min si la VM ya existe)
make verify     # checks de aceptación (✔/✘)
make urls       # URLs de las UIs
make down       # destruye el entorno
```

`make up` es idempotente: correrlo de nuevo no cambia nada. Si la VM estaba apagada, la prende y hace el unseal de OpenBao.

Para usar `kubectl` directamente:

```sh
export KUBECONFIG=~/.kruzer/local/kubeconfig
```

## URLs y credenciales

`make urls` muestra las URLs reales. El dominio es `<IP-de-la-VM>.nip.io`, así que no hace falta editar `/etc/hosts`.

| UI | URL | Usuario | Credencial |
|---|---|---|---|
| Argo CD | `http://argocd.<IP>.nip.io/` | `admin` | `make argocd-password` |
| Grafana | `http://grafana.<IP>.nip.io/` | `admin` | `make grafana-password` |
| Prometheus | `http://prometheus.<IP>.nip.io/` | — | — |
| Alertmanager | `http://alertmanager.<IP>.nip.io/` | — | — |
| OpenBao | `http://bao.<IP>.nip.io/ui/` | token | `make openbao-token` |

Los targets de credenciales **copian al portapapeles** y nunca imprimen el valor. Todo es HTTP: TLS está fuera del alcance de la fase 0.

## Cómo está armado: dos capas

```
infra (cambia por entorno)              plataforma (igual en todos los entornos)
make infra-up ENV=local                 make platform-up ENV=local
  infra/rke2-local/  → VM + RKE2           bootstrap/  → deploy key, Argo CD, app raíz
  infra/eks/ (futuro, Terraform)           Argo CD     → apps/ + platform/* desde Git
            │                                         ▲
            └── contrato: ~/.kruzer/<env>/kubeconfig ─┘
                          ~/.kruzer/<env>/cluster.yaml   (domain, ingressIP)
```

- **Infra** crea el clúster y escribe el contrato. Lo único específico de RKE2 y Multipass vive en `infra/rke2-local/` (`make lint` lo controla).
- **Plataforma** solo lee el contrato. Instala Argo CD una vez y aplica la **app raíz** (`apps/`, app of apps). Desde ahí Argo CD deploya cada componente desde Git, incluido él mismo.
- `make up` = `infra-up` + `platform-up`.

### Estructura del repo

```
Makefile                 entrada: make help
infra/rke2-local/        capa de infra local (cloud-init, up.sh, down.sh)
bootstrap/               capa de plataforma: bootstrap.sh y la app raíz
apps/                    chart app of apps: una Application de Argo CD por componente
platform/<componente>/   values comunes y manifests propios de cada componente
clusters/<env>/          lo único que cambia por entorno:
  infra.yaml             VM, versión de RKE2, CNI
  values.yaml            repo, versiones de charts, componentes prendidos
  overrides/             values del entorno por componente
scripts/                 lint, render, verify, wait-apps, openbao-init
```

### Orden de sincronización (sync waves)

| Wave | Apps |
|---|---|
| -3 | `argocd`, `traefik`, `local-path` |
| -2 | `openbao` (queda `Progressing` hasta el unseal, que hace `make up`) |
| -1 | `external-secrets` |
| 0 | `secret-stores` (`ClusterSecretStore` `platform-secrets`) |
| 1 | `monitoring`, `secrets-demo` |

## Cambiar algo

Todo cambio al clúster pasa por Git: **commit y push a `main`**, y Argo CD lo aplica solo en 2-3 minutos. Nada de `kubectl apply` a mano: el self-heal lo revierte.

| Quiero cambiar | Dónde |
|---|---|
| Recursos de la VM, versión de RKE2, CNI | `clusters/local/infra.yaml` (requiere `make down && make up`) |
| Versión de un chart, prender o apagar un componente | `clusters/local/values.yaml` |
| Values de un componente (todos los entornos) | `platform/<componente>/values.yaml` |
| Values de un componente solo en local | `clusters/local/overrides/<componente>.yaml` |
| Owner o rama del repo que sigue Argo CD | `clusters/local/values.yaml` → `repo` |

Antes de commitear: `make lint` (valida YAML y shell, versiones fijadas, renderiza lo que aplicaría Argo CD y lo valida con kubeconform).

### Secrets

Los valores **nunca** pasan por Git. El flujo es: backend (OpenBao en local) → `ClusterSecretStore` **`platform-secrets`** → `ExternalSecret` → `Secret` de Kubernetes.

- Rutas en el backend: `platform/<namespace>/<nombre>` (las mismas que se usarán en AWS Secrets Manager).
- Un `ExternalSecret` solo nombra el store `platform-secrets`, nunca el backend. Ejemplo: [`platform/secrets-demo/external-secret.yaml`](platform/secrets-demo/external-secret.yaml).
- Para escribir un valor en OpenBao: la UI (`make openbao-token`) o la CLI dentro del pod, pasando el token por stdin.

### Sumar un entorno (por ejemplo, EKS)

No hace falta tocar `apps/`, `bootstrap/` ni `platform/`:

1. `infra/eks/`: un proveedor (Terraform/OpenTofu) que cree el clúster y escriba el mismo contrato (`~/.kruzer/eks/kubeconfig` y `cluster.yaml`).
2. `clusters/eks/infra.yaml` con `provider: eks`.
3. `clusters/eks/values.yaml`: `secretStores.backend: aws-secrets-manager`, `openbao` y `localPath` apagados.
4. `clusters/eks/overrides/`: Traefik detrás de un NLB, StorageClass de EBS, persistencia, réplicas.

Detalle en `specs/fase-0/plan.md` §10.

## Material sensible local

Vive en `~/.kruzer/`, **fuera del repo** y con permisos `600`. Nunca se imprime ni se commitea.

| Archivo | Qué es | Al hacer `make down` |
|---|---|---|
| `~/.kruzer/deploy-key` | Clave SSH de solo lectura con la que Argo CD lee el repo | Se conserva (sigue registrada en GitHub) |
| `~/.kruzer/local/kubeconfig` | Acceso admin al clúster | Se borra |
| `~/.kruzer/local/cluster.yaml` | Contrato infra → plataforma (no sensible) | Se borra |
| `~/.kruzer/local/openbao-init.json` | Unseal key y root token de OpenBao | Se borra (sin el clúster no sirven) |

Si se pierde `openbao-init.json` con el clúster vivo, los datos de OpenBao quedan inaccesibles: recrear con `make down && make up`.

## OpenBao: unseal y reinicios

OpenBao arranca **sellado** cada vez que su pod se reinicia (por ejemplo, al reiniciar la VM o la Mac). Mientras está sellado:

- los `Secret` de Kubernetes que ya existen siguen ahí, así que lo que está corriendo no se cae;
- no se pueden leer valores nuevos, y la app `openbao` aparece `Progressing`.

Para resolverlo: `make up` (lo detecta y hace el unseal) o solo `make unseal`. Después del unseal, el script le pide a External Secrets que resincronice todo de inmediato.

## Verificación y CI

- `make lint`: estático (ver "Cambiar algo").
- `make scan`: gitleaks sobre todo el historial y el árbol de trabajo.
- `make verify`: ~55 checks contra el entorno que está corriendo, incluido el flujo de punta a punta de External Secrets (escribe un valor nuevo en la ruta de demo y compara hashes). El mapa de criterios de aceptación → checks está en la cabecera de `scripts/verify.sh`.
- CI (`.github/workflows/ci.yml`): gitleaks del historial completo y `make lint` en cada PR y push a `main`, en runners de GitHub, con herramientas fijadas por checksum.

## Troubleshooting

**Los nombres `*.nip.io` no resuelven.** Algunos routers bloquean respuestas DNS que apuntan a IPs privadas (protección contra DNS rebinding). `make dns-check` lo detecta. Arreglo de una vez en macOS (solo afecta a `*.nip.io`):

```sh
sudo mkdir -p /etc/resolver && echo 'nameserver 1.1.1.1' | sudo tee /etc/resolver/nip.io
```

**Una app queda `Progressing` o `Degraded`.**
- `openbao` `Progressing`: está sellado → `make unseal`.
- `secrets-demo` o `monitoring` `Degraded` después de un reinicio: External Secrets todavía no resincronizó. Si OpenBao estaba sellado, `make unseal` lo abre y fuerza el resync. Si ya estaba abierto, External Secrets reintenta solo (puede tardar unos minutos).
- Otros casos: `kubectl -n argocd get applications` y la UI de Argo CD muestran el recurso y el error.

**Cambié algo en Git y no se aplica.** Argo CD consulta Git cada 2-3 minutos. Si la app raíz no avanza de commit, revisar que el push llegó a `main` y que `make verify` muestre "Argo CD reads the repo".

**Argo CD se rompió por un values inválido.** Si Argo CD no puede sincronizarse a sí mismo: corregir el values, commit y push, y después `FORCE=1 make platform-up` lo reinstala desde el repo.

**Cambió la IP de la VM.** `make up` actualiza el contrato y todos los hostnames. Si `kubectl` falla por el certificado de la API (que se generó con la IP anterior): `make down && make up`.

**Falta memoria.** La VM usa 10 GB (`clusters/local/infra.yaml`). Se puede probar con menos para una corrida (`make up VM_MEMORY=8G` al crearla), pero las fases siguientes van a necesitar más. No conviene tener otras VMs grandes prendidas al mismo tiempo.

**La deploy key.** Si `make up` dice que la key tiene permisos de escritura, borrarla en GitHub (Settings → Deploy keys) y volver a correr. Sin `gh` autenticado, `make up` imprime la clave **pública** para registrarla a mano.

## Reglas de seguridad

Están en [`CLAUDE.md`](CLAUDE.md) y aplican a personas y agentes. En resumen: nunca escribir valores de secrets en archivos, commits ni mensajes; gitleaks en pre-commit y en CI; material sensible solo en `~/.kruzer/`; y si un secret se filtra, rotarlo de inmediato (borrarlo del historial no alcanza).
