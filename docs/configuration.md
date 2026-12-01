# Configuración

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

Diseño completo y decisiones: [`specs/fase-0/plan.md`](../specs/fase-0/plan.md).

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
docs/                    esta documentación
specs/                   spec, plan y tareas de cada fase
```

### Componentes

| Componente | Para qué | Versión |
|---|---|---|
| RKE2 + Cilium | Kubernetes de un nodo en una VM local (Multipass) | RKE2 `v1.36.6+rke2r2` |
| Argo CD | GitOps: aplica este repo y se gestiona a sí mismo | chart `10.20.2` (v3.6.3) |
| Traefik | Ingress (el mismo en todos los entornos) | chart `42.4.3` |
| local-path-provisioner | Volúmenes en el disco del nodo (solo local) | `v0.0.37` |
| OpenBao | Backend de secrets (solo local; en EKS será AWS Secrets Manager) | chart `0.30.8` (v2.7.3) |
| External Secrets Operator | Lleva los secrets del backend a Secrets de Kubernetes | chart `2.15.0` |
| kube-prometheus-stack | Prometheus, Grafana y Alertmanager | chart `94.3.0` |

La fuente de verdad de las versiones es [`clusters/local/`](../clusters/local/); esta tabla es un resumen.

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

Para una prueba puntual, las variables de infra se pueden sobreescribir al crear la VM (por ejemplo, `make up VM_MEMORY=8G`).

### Validar antes de commitear

- `make lint`:
  - valida el YAML y los scripts (shellcheck);
  - exige versiones fijadas, también en las imágenes que traen los charts;
  - renderiza lo que aplicaría Argo CD y lo valida con kubeconform;
  - controla que la capa de plataforma no tenga nada específico de RKE2.
- `make scan`: gitleaks sobre todo el historial y el árbol de trabajo.
- El hook de pre-commit (`make hooks`) corre gitleaks sobre lo que se va a commitear.

## Sumar un entorno (por ejemplo, EKS)

No hace falta tocar `apps/`, `bootstrap/` ni `platform/`:

1. `infra/eks/`: un proveedor (Terraform/OpenTofu) que cree el clúster y escriba el mismo contrato (`~/.kruzer/eks/kubeconfig` y `cluster.yaml`).
2. `clusters/eks/infra.yaml` con `provider: eks`.
3. `clusters/eks/values.yaml`: `secretStores.backend: aws-secrets-manager`, `openbao` y `localPath` apagados.
4. `clusters/eks/overrides/`: Traefik detrás de un NLB, StorageClass de EBS, persistencia, réplicas.

Qué cambia y qué no al pasar a EKS: [`specs/fase-0/plan.md`](../specs/fase-0/plan.md) §10.
