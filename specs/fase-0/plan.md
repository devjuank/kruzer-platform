# Fase 0 — Plan técnico

Estado: **propuesto, pendiente de aprobación**. No se implementa nada hasta que Juank lo apruebe.

Fuentes: `specs/fase-0/spec.md`, `docs/architecture.md` y el proyecto de referencia `rke2-gitops-observability` (de ahí se toman la VM con Multipass + cloud-init, el enfoque de `verify.sh`, el `dns-check` de nip.io, la solución del status de los Ingress y los valores de kube-prometheus-stack ya probados).

---

## 1. Principio rector: dos capas, un contrato

El repo se divide en **dos capas independientes**:

| Capa | Qué hace | Varía por entorno | Comando |
|---|---|---|---|
| **Infra** | Crea el clúster (nodos, Kubernetes, CNI, red) y entrega un kubeconfig y los datos del clúster | **Sí**: un proveedor por entorno (`infra/rke2-local/` hoy; `infra/eks/` en el futuro) | `make infra-up ENV=local` |
| **Plataforma** | Bootstrap de Argo CD y, desde ahí, todo lo demás por GitOps | **No en el código**: solo cambian los values de cada entorno | `make platform-up ENV=local` |

`make up` = `infra-up` + `platform-up`. `make down` = `infra-down`.

**Contrato entre las capas.** Cada proveedor de infra, cuando termina, deja en `~/.kruzer/<env>/`:
- `kubeconfig` (permisos 600);
- `cluster.yaml`, con los datos del clúster que solo se conocen en runtime (sin nada sensible): `domain` y, si aplica, `ingressIP`.

La capa de plataforma **solo lee ese contrato**. No sabe si el clúster es RKE2 en Multipass o EKS. Para sumar EKS en el futuro hay que escribir `infra/eks/` (Terraform/OpenTofu) que cumpla el mismo contrato, más `clusters/eks/`. La capa de plataforma no se toca.

**Regla para decidir en qué capa va cada cosa:** lo que crea o configura el proveedor (nodos, CNI, addons gestionados de EKS como EBS CSI, IAM y Pod Identity, load balancers de AWS) va en **infra**. Lo que es una app de Kubernetes va en **plataforma**, con Argo CD, aunque solo se use en un entorno (por ejemplo, local-path u OpenBao en local se prenden con un toggle por entorno).

---

## 2. Decisiones que necesitan tu OK

| # | Tema | Problema | Recomendación |
|---|---|---|---|
| D1 | **RAM de la VM** | El spec propone 16 GB, pero la Mac tiene **16 GB en total**. | **10 GB** por defecto (configurable). Las fases siguientes van a apretar al host: decidir el perfil liviano o la nube antes de la fase 2. |
| D2 | **Dominio con IP dinámica** | nip.io lleva la IP de la VM, que asigna DHCP. No puede estar en Git. | Los datos del clúster que solo se conocen en runtime los entrega la capa de infra en `cluster.yaml` (§1), y el bootstrap los inyecta en la app raíz. En EKS el dominio es fijo y viene de Terraform. |
| D3 | **StorageClass** | RKE2 no trae provisioner de volúmenes; OpenBao necesita un PVC. | **local-path-provisioner** como app de Argo CD, prendida solo en local. En EKS: EBS CSI como addon (capa de infra). |
| D4 | **Unseal de OpenBao** | Al reiniciar la VM, OpenBao arranca sellado. | `make platform-up` detecta si está sellado y hace el unseal con la key de `~/.kruzer/local/`. También existe `make unseal`. 1 key share en local. |
| D5 | **Configuración de OpenBao** | Mounts, auth y policies no son recursos de K8s. | Script idempotente. Las policies viven en Git. Más adelante, OpenTofu. Solo aplica a local: en EKS el backend es AWS Secrets Manager. |
| D6 | **Rama que sigue Argo CD** | Argo CD solo ve lo pusheado. | Commits directos a `main` y push por tarea en la fase 0. La rama es configurable. **Necesito tu OK para pushear.** |
| D7 | **Deploy key** | `make up` no debería tener pasos manuales. | Se registra sola como solo lectura con `gh`. Es parte del bootstrap de plataforma (es la credencial de Argo CD), no de la infra. |
| D8 | **Traefik upstream** (cambia un supuesto del spec) | El spec asumía el Traefik que trae RKE2, que se configura con `HelmChartConfig`, un recurso que solo existe en RKE2. EKS no trae Traefik. | **Desactivar el Traefik de RKE2 e instalar el chart oficial de Traefik con Argo CD** en todos los entornos. Así cumple la arquitectura ("el mismo en todos los entornos"). Solo cambian los values: hostPort en local, Service LoadBalancer detrás de un NLB en EKS. |
| D9 | **CNI** | La fase 4 necesita filtrar la salida por dominio, y la arquitectura menciona Cilium. Cambiar el CNI con el clúster andando es caro. | **Decidido: Cilium** (`cni: cilium`, chart `rke2-cilium` 1.20.400 en RKE2 v1.36.6), y también en EKS. Filtra por dominio de forma nativa (FQDN policies) y trae Hubble. El chart de RKE2 trae `cni.chainingMode: portmap`, así que hostPort funciona (Traefik en local). Es una decisión de la capa de infra: no cambia nada de la plataforma. |
| D10 | Carpeta del spec | Estaba en `specs.md/`. | Ya renombrada a `specs/`. |

Nota: en la máquina existe la VM `rke2` del proyecto de referencia (apagada). Kruzer usa otra VM (`kruzer`). No conviene tener las dos prendidas a la vez.

---

## 3. Versiones (fijadas)

Consultadas el 2026-12-01.

| Componente | Versión | Dónde se define |
|---|---|---|
| Ubuntu (VM) | 24.04 LTS arm64 | `clusters/local/infra.yaml` |
| RKE2 | `v1.36.6+rke2r2` | `clusters/local/infra.yaml`. **Verificado en T4**: EKS soporta Kubernetes 1.36 desde el 2026-06-02 (plataforma `eks.3`; [anuncio de AWS](https://aws.amazon.com/about-aws/whats-new/2026/06/amazon-eks-distro-kubernetes-version-1-36)). Con 14 meses de soporte estándar, el fin estimado es agosto de 2027: antes de pasar a producción, revisar la [página de versiones de EKS](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions-standard.html) y subir las dos capas juntas. |
| Traefik (chart `traefik`) | `42.4.3` | `clusters/local/values.yaml`. La v43.0.0 salió hace una semana y es un major nuevo: se espera. |
| Argo CD (chart `argo-cd`) | `10.20.2` (Argo CD `v3.6.3`) | `clusters/local/values.yaml` |
| local-path-provisioner | `v0.0.37` | `clusters/local/values.yaml` |
| OpenBao (chart `openbao`) | `0.30.8` (OpenBao `v2.7.3`) | `clusters/local/values.yaml` |
| External Secrets Operator | `2.15.0` | `clusters/local/values.yaml` |
| kube-prometheus-stack | `94.3.0` | `clusters/local/values.yaml`. Si el major nuevo rompe algo, se vuelve a 93.10.1 (validada en la referencia). |

Herramientas locales (`make check-tools`): `multipass`, `kubectl`, `helm` (v4), `yq`, `jq`, `gh`, `gitleaks`, `kubeconform` y `shellcheck`. En el CI se instalan con versión fija y checksum (gitleaks `v8.30.1`, kubeconform `v0.8.0`, helm `v4.3.2`), y las actions se fijan por SHA.

---

## 4. Estructura del repo

```
kruzer-platform/
├── Makefile                       # Despacha a la capa de infra según ENV, y corre la capa de plataforma
├── README.md
├── .gitignore  .gitleaks.toml  .githooks/pre-commit
├── .github/workflows/ci.yml
│
├── infra/                         # CAPA DE INFRA: un proveedor por carpeta
│   └── rke2-local/
│       ├── cloud-init.yaml        # RKE2 fijado, Traefik incluido desactivado, CNI
│       ├── up.sh                  # Crea o prende la VM; escribe kubeconfig + cluster.yaml
│       └── down.sh
│   #   eks/                       # FUTURO (no se crea en la fase 0): Terraform/OpenTofu, mismo contrato
│
├── bootstrap/                     # CAPA DE PLATAFORMA: arranque agnóstico del clúster
│   ├── bootstrap.sh               # Deploy key → Argo CD → Secret del repo → app raíz
│   └── root-app.yaml
│
├── apps/                          # Chart app of apps (igual para todos los entornos)
│   ├── Chart.yaml
│   └── templates/                 # project.yaml + una Application por componente, con toggle `enabled`
│
├── clusters/                      # Lo único que cambia por entorno
│   └── local/
│       ├── infra.yaml             # Config de la capa de infra: proveedor, VM, versión de RKE2, CNI
│       ├── values.yaml            # Config de plataforma: repo, versiones, componentes prendidos
│       └── overrides/             # Values por entorno de cada componente (storage, réplicas, exposición)
│           ├── traefik.yaml
│           ├── openbao.yaml
│           ├── secret-stores.yaml
│           └── monitoring.yaml
│
├── platform/                      # Config común de cada componente (no depende del entorno)
│   ├── argocd/values.yaml
│   ├── traefik/values.yaml
│   ├── local-path/values.yaml
│   ├── openbao/{values.yaml, policies/}
│   ├── external-secrets/values.yaml
│   ├── secret-stores/             # Chart local: ClusterSecretStore "platform-secrets" (backend según values)
│   ├── monitoring/{values.yaml, manifests/}
│   └── secrets-demo/
│
├── scripts/
│   ├── lib.sh  wait-apps.sh  openbao-init.sh  lint.sh  verify.sh
│
├── docs/architecture.md
└── specs/fase-0/{spec,plan,tasks}.md
```

**Values en dos capas.** Cada Application de Argo CD usa `platform/<c>/values.yaml` (lo común) + `clusters/<env>/overrides/<c>.yaml` (lo del entorno), en ese orden. Para sumar EKS se **agregan** archivos en `clusters/eks/`, sin tocar los existentes.

**Nada específico de RKE2 fuera de `infra/rke2-local/`.** `platform/`, `apps/` y `bootstrap/` no usan recursos de RKE2 (`HelmChart`, `HelmChartConfig`) ni comandos de Multipass. `make lint` lo chequea con un grep.

---

## 5. Configuración en un solo lugar (por entorno)

Cada dato se define una sola vez:

```yaml
# clusters/local/infra.yaml — lo lee solo infra/rke2-local/
provider: rke2-local
vm:   { name: kruzer, cpus: 4, memory: 10G, disk: 80G, image: "24.04" }
rke2: { version: v1.36.6+rke2r2, cni: canal }     # cni según D9
```

```yaml
# clusters/local/values.yaml — lo leen el bootstrap y Argo CD (app raíz)
env: local
repo: { url: git@github.com:devjuank/kruzer-platform.git, revision: main }
# domain / ingressIP: vienen de ~/.kruzer/local/cluster.yaml (contrato de infra)
components:
  argocd:          { enabled: true, repo: https://argoproj.github.io/argo-helm, chart: argo-cd, version: 10.20.2 }
  traefik:         { enabled: true, repo: https://traefik.github.io/charts, chart: traefik, version: 42.4.3 }
  localPath:       { enabled: true, repo: https://github.com/rancher/local-path-provisioner.git, path: deploy/chart/local-path-provisioner, version: v0.0.37 }
  openbao:         { enabled: true, repo: https://openbao.github.io/openbao-helm, chart: openbao, version: 0.30.8 }
  externalSecrets: { enabled: true, repo: https://charts.external-secrets.io, chart: external-secrets, version: 2.15.0 }
  secretStores:    { enabled: true, backend: openbao }   # en EKS: aws-secrets-manager
  monitoring:      { enabled: true, repo: https://prometheus-community.github.io/helm-charts, chart: kube-prometheus-stack, version: 94.3.0 }
  secretsDemo:     { enabled: true }
```

El owner del repo aparece solo en `repo.url`. El registry (GHCR) se suma acá en la fase 1.

---

## 6. Comandos

**Capa de infra** (`make infra-up ENV=local` → `infra/rke2-local/up.sh`):
1. Si la VM no existe, la crea con `multipass launch` y el cloud-init renderizado con la versión de RKE2 y el CNI. Si existe y está apagada, la prende. Si está corriendo, no hace nada.
2. cloud-init: instala RKE2 fijado, **desactiva el Traefik incluido con `ingress-controller: none`** (confirmado en T4 en la [documentación de RKE2](https://docs.rke2.io/networking/networking_services): RKE2 no instala ningún ingress controller; se prefiere a `disable: rke2-traefik`, que según reportes de la comunidad deja un job de CRDs suelto), configura el CNI y agrega la IP a `tls-san`. Los CRDs de Traefik los instala el chart upstream.
3. Escribe `~/.kruzer/local/kubeconfig` (600) y `~/.kruzer/local/cluster.yaml` (`domain: <IP>.nip.io`, `ingressIP: <IP>`).

`make infra-down ENV=local`: `multipass delete --purge` y borra `~/.kruzer/local/` salvo la deploy key.

`ENV=eks` hoy responde "proveedor no implementado" (lo decide el campo `provider` de `clusters/<env>/infra.yaml`).

**Capa de plataforma** (`make platform-up ENV=local`, que solo lee el contrato):
1. `check-tools`.
2. **Deploy key**: genera `~/.kruzer/deploy-key` (ed25519) si no existe y la registra con `gh` como solo lectura (D7).
3. **Argo CD**: si no está instalado, `helm template` del chart fijado con `platform/argocd/values.yaml` → `kubectl apply --server-side`. Se usa `helm template` y no `helm install` para que ningún release de Helm compita con Argo CD, que adopta los recursos.
4. **Secret del repositorio** desde la clave privada, por stdin y sin imprimirla.
5. **App raíz** con `clusters/<env>/values.yaml` + `domain`/`ingressIP` del contrato. Si la IP cambia, volver a correr el comando actualiza los hostnames.
6. **OpenBao** (solo si está prendido en el entorno): espera el pod y corre `scripts/openbao-init.sh`.
7. **wait**: todas las apps `Synced` y `Healthy`. Después, `dns-check` y `urls`.

Otros: `make verify`, `make lint`, `make hooks`, `make unseal`, `make status`, `make argocd-password` y `make grafana-password`. Los dos últimos copian al portapapeles (`pbcopy`) y no imprimen nada.

---

## 7. Argo CD: app of apps y autogestión

- La app raíz apunta a `apps/` y renderiza el `AppProject platform` y una Application por cada componente con `enabled: true`.
- **Autogestión**: la Application `argocd` usa el mismo chart, versión y values que el bootstrap. Un cambio en `platform/argocd/values.yaml` se aplica solo (criterio 5).
- `automated: { prune: true, selfHeal: true }`, retry con backoff y `ServerSideApply=true`. Los CRDs llevan `Prune=false`.
- **Health de las Applications hijas** agregado en `configs.cm`, para que las sync waves esperen de verdad.
- `AppProject platform`: solo permite como orígenes este repo y los repos de charts de la config.
- Values tomados de la referencia: `server.insecure`, sin Dex ni notifications, recursos ajustados. El SSO llega con Keycloak (fase 4).

---

## 8. Secrets: OpenBao + External Secrets

**Store neutro.** Hay un único `ClusterSecretStore` llamado **`platform-secrets`**. Ningún `ExternalSecret` nombra el backend. El chart local `platform/secret-stores/` renderiza el provider según `backend`: `openbao` en local y, en el futuro, `aws-secrets-manager` con Pod Identity en EKS. Migrar es cambiar un values: ningún servicio se toca.

**Convención de rutas** (igual en OpenBao y AWS Secrets Manager): `platform/<namespace>/<nombre>` para la plataforma y, más adelante, `services/<servicio>/<nombre>`.

**OpenBao** (solo local, namespace `openbao`):
- Standalone, persistente en un PVC (local-path) y 1 réplica. No es modo dev.
  - **Desvío (T10):** el plan decía storage raft. El chart 0.30.8 (OpenBao 2.7) usa por defecto **pebbledb** para el modo standalone, y se mantiene ese default. Raft se había elegido como "el mismo camino que un HA futuro", pero OpenBao solo corre en local (en EKS el backend es AWS Secrets Manager), así que ese argumento no aplica. El default del chart es menos configuración propia.
- UI en `bao.<domain>`, HTTP en local. `server.authDelegator.enabled: true`.
- El readiness probe (`bao status`) falla mientras está sellado: la app queda `Progressing` y las waves siguientes esperan.

**`scripts/openbao-init.sh`** (idempotente; nunca imprime keys ni tokens):
1. Si no está inicializado: `bao operator init -key-shares=1 -key-threshold=1` → `~/.kruzer/local/openbao-init.json` (600). Si el archivo existe y OpenBao no está inicializado, falla en vez de pisarlo.
2. Si está sellado: unseal.
3. Configuración: KV v2 en `secret/`, Kubernetes auth, policy `external-secrets` desde Git (solo lectura sobre `secret/data/platform/*`) y role `external-secrets` para el service account de ESO.
4. Seed, solo si la ruta no existe: `platform/monitoring/grafana-admin` (contraseña aleatoria, directo a OpenBao) y `platform/demo/example` (valor de ejemplo no sensible).

Al reiniciar la VM, los `Secret` ya materializados siguen existiendo. `make platform-up` o `make unseal` resuelve el sellado.

**External Secrets Operator**: igual en todos los entornos, con un values común.

**Ejemplo funcional** (`secrets-demo`, namespace `kruzer-demo`): un `ExternalSecret` con refresh de 1 minuto. `verify.sh` escribe un valor nuevo y compara hashes, nunca valores (criterio 7).

**Grafana**: un `ExternalSecret` en `monitoring` (wave -1 dentro de la app) crea `grafana-admin`, que el chart usa con `admin.existingSecret`. Grafana solo toma la contraseña en el primer arranque: si cambia, hay que reiniciar el pod. Queda documentado.

---

## 9. Ingress, observabilidad y orden de sync

**Traefik (upstream, D8)**:
- Común: IngressClass `traefik` por defecto y entrypoints `web`/`websecure`.
- Override local: hostPort 80/443 en el nodo, Service `ClusterIP` y `providers.kubernetesIngress.ingressEndpoint.ip = ingressIP`. Esto es lo que en la referencia evitaba que los Ingress quedaran `Progressing`.
- Override EKS (futuro): Service `LoadBalancer` con anotaciones de NLB y `publishedService` habilitado.
- Hostnames: `argocd.`, `grafana.`, `prometheus.`, `alertmanager.` y `bao.` + `<domain>`.

**kube-prometheus-stack**: values de la referencia, con Alertmanager habilitado (lo pide el spec). Sin persistencia y con 1 día de retención en local (override). Monitores del control plane deshabilitados (en RKE2 escuchan en 127.0.0.1; en EKS el control plane es gestionado: aplica igual). `serviceMonitorSelectorNilUsesHelmValues: false`. Criterio 6: cambiar un valor de Grafana en Git y verlo por la API.

**Sync waves:**

| Wave | Apps |
|---|---|
| -3 | `argocd`, `traefik`, `local-path` |
| -2 | `openbao` (queda `Progressing` hasta el unseal) |
| -1 | `external-secrets` |
| 0 | `secret-stores` |
| 1 | `monitoring`, `secrets-demo` |

---

## 10. Portabilidad a EKS (qué va a hacer falta y qué no)

| Parte | En EKS | Esfuerzo |
|---|---|---|
| `apps/`, `bootstrap/`, `platform/*`, Argo CD, ESO, Traefik, kube-prometheus-stack | Sin cambios de código | Ninguno |
| Config del entorno | `clusters/eks/{infra.yaml, values.yaml, overrides/}` | Archivos nuevos |
| Crear el clúster | `infra/eks/` con Terraform/OpenTofu: VPC, EKS, nodos Graviton, CNI, addon EBS CSI, Pod Identity de ESO, NLB. Escribe el mismo contrato (`kubeconfig` + `cluster.yaml`) | Trabajo nuevo, no retrabajo |
| Secrets | `secretStores.backend: aws-secrets-manager`; mismas rutas. OpenBao apagado | Un values + carga de valores |
| Storage | local-path apagado; StorageClass de EBS desde el addon | Un toggle |
| Exposición, TLS y DNS | NLB + Route53 + certificados (cert-manager o ACM): componentes nuevos de plataforma | Trabajo nuevo (gap #12 de la arquitectura) |
| Persistencia, alta disponibilidad, backups | Overrides de réplicas y persistencia; almacenamiento remoto de métricas | Values por entorno, más adelante |
| Repo privado | Deploy key → GitHub App (ya previsto) | Chico |

**Decisiones de hoy que protegen la portabilidad:**
1. Dos capas con contrato (§1).
2. Traefik upstream en todos los entornos (D8).
3. Values comunes + overrides por entorno (§4).
4. `ClusterSecretStore` neutro, `platform-secrets` (§8).
5. Nada específico de RKE2 fuera de `infra/rke2-local/`, chequeado por el lint.
6. Versión menor de Kubernetes soportada por EKS (§3).
7. arm64 en local y **Graviton (arm64)** en EKS. Imágenes multi-arch de todas formas.
8. CNI elegido pensando en los dos entornos (D9).

---

## 11. Higiene, lint y CI

- **`.gitignore`** (primer commit): `.env*`, `kubeconfig*`, `*.kubeconfig`, `*.pem`, `*.key`, `*.p12`, `*.tfstate*`, `.terraform/`, `.kruzer/`, `.claude/settings.local.json`, `.DS_Store` y archivos de editores.
- **Pre-commit**: `.githooks/pre-commit` con `gitleaks git --staged`, activado con `make hooks`. Sin el framework de Python.
- **`make lint`**:
  1. Todo el YAML parsea.
  2. `helm template apps/` por entorno → `kubeconform`.
  3. `helm template` de cada chart upstream con values comunes + overrides del entorno → `kubeconform`.
  4. Charts locales y manifests propios → `kubeconform`.
  5. `shellcheck` de scripts y hooks.
  6. Versiones fijadas: falla con `latest`, vacíos o `HEAD`.
  7. **Portabilidad**: falla si aparece `helm.cattle.io` o `multipass` fuera de `infra/`.
- **CI**: `pull_request` y `push` a `main`, runners de GitHub, `contents: read`, sin secrets y sin `pull_request_target`. Jobs: `gitleaks` (historial completo) y `lint`.

---

## 12. Verificación (`make verify ENV=local`)

`scripts/verify.sh` (✔/✘ con reintentos), solo contra el contrato (kubeconfig + `cluster.yaml`):
- Nodo `Ready`; pods `Running` o `Completed`.
- Todas las Applications `Synced` y `Healthy`.
- OpenBao inicializado y no sellado; `platform-secrets` `Ready`.
- ESO de punta a punta con cambio de valor (hash).
- Grafana: login por el ingress, datasource con datos y dashboards cargados.
- UIs de Argo CD y OpenBao por el ingress.
- nip.io resuelve (aviso, no falla).

Los criterios 5 y 6 se verifican a mano una vez, con un commit real.

---

## 13. Riesgos conocidos

- **kube-prometheus-stack 94.x**: si rompe, se vuelve a 93.10.1.
- **Argo CD autogestionado**: un values roto puede dejarlo sin poder sincronizarse. Mitigación: lint antes del commit y `make platform-up FORCE=1` reinstala.
- **Traefik upstream en RKE2**: hay que confirmar que el Traefik incluido queda bien desactivado y que el hostPort no choca con nada (T5/T8).
- **Memoria**: 10 GB alcanzan para la fase 0; las siguientes aprietan al host (D1).
- **Cambio de IP de la VM**: el certificado de la API quedó con la IP anterior. Puede requerir `make down && make up`. Queda en el troubleshooting.

---

## 14. Resultado de la implementación: desvíos y hallazgos

La fase 0 quedó implementada y aceptada (T19, 2026-12-01). Este registro junta lo que cambió respecto del plan y lo que se aprendió al implementar.

**Desvíos del plan:**

| Tema | Plan | Implementado | Por qué |
|---|---|---|---|
| Storage de OpenBao | raft | pebbledb (default del chart 0.30.8) | OpenBao solo corre en local, así que el argumento de HA no aplica (§8) |
| `make verify`, `make up`, `make down` | T16-T17 | desde T8, y crecen por tarea | Pedido de Juank: checks repetibles y CI en verde en cada tarea |
| Documentación | un README | README corto + `docs/` por tema (T18b) | Vienen más fases; queda listo para TechDocs (fase 1) |
| Riesgos de §13 | — | kube-prometheus-stack 94.x y Traefik upstream en RKE2 funcionaron sin cambios | — |

**Hallazgos de la implementación** (cada uno quedó corregido y, cuando aplica, cubierto por `verify` o `lint`):

- **CI vs. macOS:** `mktemp -t` sin `XXXXXX` funciona en macOS pero no en Linux. El CI estuvo rojo 6 commits sin que se revisara. Desde entonces, el CI en verde es parte del cierre de cada tarea.
- **bash 3.2 de macOS:** sin `mapfile`, y los arrays vacíos fallan con `set -u`.
- **`grep -q` después de un pipe:** con `pipefail`, puede producir SIGPIPE en el comando anterior y hacer fallar un check al azar. Apareció recién en T19.
- **RKE2 + Cilium:** el operator trae 2 réplicas y en un solo nodo una queda `Pending`. Se fijó en 1 desde el cloud-init.
- **Reinicio de la VM:** la API tarda en responder aunque el kubeconfig ya exista; `up.sh` la espera.
- **Charts upstream:**
  - local-path-provisioner usaba `busybox:latest` para su pod auxiliar. `lint` ahora valida todas las imágenes renderizadas, también las embebidas en ConfigMaps.
  - Traefik 42.x cambió la clave de access logs.
  - Traefik 3.7 todavía no tiene `reportNodeInternalIPs`.
- **ESO:** después de que OpenBao estuvo sellado, ESO reintenta con backoff exponencial (hasta ~16 min) e ignora el `refreshInterval`. Tras un unseal, `openbao-init.sh` fuerza el resync (`force-sync`). Además, `make up` espera a que todos los `ExternalSecret` estén sincronizados.
- **ESO + Argo CD:** el cert-controller inyecta CAs en el webhook y en los CRDs. Se ignoran con `ignoreDifferences` y `RespectIgnoreDifferences`.
- **Argo CD consulta Git cada ~2-3 min:** `wait-apps.sh` y `verify` esperan a que la app raíz esté en el último commit. Si no, se puede dar por bueno un estado viejo.
- **Grafana:** usa ~500Mi al arrancar; el límite subió a 768Mi.
- **Idempotencia estricta:** los archivos del contrato solo se reescriben si cambian, y dos `make up` seguidos no cambian nada.
- **Transitorios de red:** la descarga de charts en el CI se reintenta.

**Aceptación (T19):** `make down` → `make up` desde cero (8 min 51 s, sin pasos manuales) → `make verify` (55 ✔). La VM recibió otra IP (`.6`) y todo se ajustó solo. El detalle por criterio está en `tasks.md` (T19).

**Pendientes para fases siguientes:**
- Capacidad del host (D1): la VM ya usa ~5,5 GB de 10. Decidir el perfil liviano o la nube antes de la fase 2.
- El root token de OpenBao se guarda en `~/.kruzer/` por comodidad local. Evaluar revocarlo después de configurar.
- TLS, persistencia de métricas y backups siguen fuera de alcance.
