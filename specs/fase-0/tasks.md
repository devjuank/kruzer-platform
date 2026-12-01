# Fase 0 — Tareas

Se ejecutan en orden, una por vez. **Cierre de cada tarea** (desde T9):

1. Implementar, y sumar a `scripts/verify.sh` los checks de la tarea (los checks manuales pasan a ser repetibles).
2. `make lint` en verde (gitleaks lo corre el hook en el commit).
3. Commit (Conventional Commits) y push. Si la tarea toca el clúster: `make verify` en verde después de que Argo CD sincronice. `wait-apps.sh` espera a que la app raíz esté en el último commit.
4. **CI en verde** en GitHub (`gh run watch`). Una tarea con el CI rojo no está terminada.
5. Revisar `git status --ignored`: si la tarea genera archivos nuevos que no se deben commitear, agregarlos al `.gitignore`.
6. Marcar `[x]`.

Las tareas T1-T8 se cerraron antes de este proceso. Sus checks se sumaron a `verify.sh` y el CI roto de T7-T8 (`mktemp` de macOS) se corrigió en `9f9fc21`.

Referencias: `plan.md` §N. CNI decidido: Cilium (D9).

---

## Base del repo

- [x] **T1 — Higiene del repo y primer commit** (§11)
  - `.gitignore`, `.gitleaks.toml`, `.githooks/pre-commit` (se activa con `git config core.hooksPath .githooks`; desde T2, con `make hooks`). Primer commit con `CLAUDE.md`, `docs/` y `specs/`.
  - Verificar: `git check-ignore` confirma que se ignoran `kubeconfig`, `.env`, `x.pem`, `x.key`, `x.tfstate` y `.DS_Store`. `gitleaks git` → sin hallazgos. Un commit de prueba con un secret falso es bloqueado por el hook (se descarta).

- [x] **T2 — Config por entorno y esqueleto del Makefile** (§1, §5, §6)
  - `clusters/local/infra.yaml`, `clusters/local/values.yaml`, `scripts/lib.sh` y Makefile con `help`, `check-tools`, `hooks`, `config` y el despacho por `ENV` a `infra/<provider>/`.
  - Verificar: `make help` lista los targets. `make config ENV=local` muestra la config resuelta. `make infra-up ENV=eks` falla con "proveedor no implementado". `make check-tools` pasa o dice qué falta.

- [x] **T3 — Lint y CI** (§11)
  - `scripts/lint.sh` (YAML, shellcheck, versiones fijadas, chequeo de portabilidad; el render de charts se suma en cada tarea), `make lint` y `.github/workflows/ci.yml`.
  - Verificar: `make lint` pasa. Un `latest` de prueba lo hace fallar, igual que un `helm.cattle.io` de prueba en `platform/`. Después del push, el CI queda en verde.

## Capa de infra (RKE2 local)

- [x] **T4 — Confirmar versiones contra EKS** (§3, §10)
  - Verificar qué versiones menores de Kubernetes soporta EKS hoy y ajustar `rke2.version` si hace falta. Confirmar la opción de RKE2 para desactivar el Traefik incluido. Registrar el resultado en `plan.md`.
  - Verificar: `plan.md` §3 actualizado, con la fuente.

- [x] **T5 — `infra/rke2-local`: VM + RKE2 + contrato** (§1, §6)
  - `cloud-init.yaml` (RKE2 fijado, Traefik incluido desactivado, CNI según D9), `up.sh`, `down.sh` y targets `infra-up`, `infra-down` y `status`.
  - Verificar: nodo `Ready` con la versión fijada. **No** hay pods de `rke2-traefik`. Pods del CNI elegido `Running`. Existen `~/.kruzer/local/kubeconfig` (600) y `~/.kruzer/local/cluster.yaml` con `domain` e `ingressIP`. Un segundo `infra-up` no hace nada. `multipass stop kruzer && make infra-up` la vuelve a prender.

## Capa de plataforma

- [x] **T6 — Deploy key** (§6, D7)
  - Paso de deploy key en `bootstrap/bootstrap.sh`.
  - Verificar: `~/.kruzer/deploy-key` (600). `gh repo deploy-key list` la muestra como read-only. Un segundo run no la duplica. La clave privada no aparece en ninguna salida.

- [x] **T7 — Bootstrap de Argo CD y app raíz** (§6, §7)
  - `platform/argocd/values.yaml` (con el health check de `Application`), `bootstrap/root-app.yaml`, chart `apps/` (`project.yaml` y `argocd.yaml` con el patrón de values comunes + overrides) y target `platform-up` (por ahora hasta este paso).
  - Verificar: apps `root` y `argocd` `Synced`/`Healthy`. Argo CD lee el repo por SSH. `bootstrap.sh` no usa nada de Multipass (solo el contrato). Dos runs seguidos no fallan. **Criterio 5**: commit que cambia `platform/argocd/values.yaml` → se aplica solo.

- [x] **T8 — Traefik upstream** (§9, D8)
  - `platform/traefik/values.yaml`, `clusters/local/overrides/traefik.yaml` (hostPort, `ingressEndpoint.ip`) y app `traefik`. Ingress de Argo CD en `argocd.<domain>`.
  - Verificar: `kubectl get ingress -A` muestra la IP en ADDRESS. `http://argocd.<IP>.nip.io` → 200. App `Synced`/`Healthy`. `make dns-check` funciona.

- [x] **T9 — StorageClass local** (D3)
  - App `local-path` (`enabled` solo en local).
  - Verificar: `local-path (default)` en `kubectl get storageclass`. App `Synced`/`Healthy`.

- [x] **T10 — OpenBao (deploy)** (§8)
  - `platform/openbao/values.yaml`, override local y app `openbao` (wave -2).
  - Verificar: PVC `Bound`. Pod `Running` y `0/1 Ready` (sellado, esperado). App `Progressing`, no `Degraded`. Hecho: `make verify` queda en ✘ solo en "todas las apps Healthy" hasta el unseal de T11 (esperado).

- [x] **T11 — Init, unseal y configuración de OpenBao** (§8, D4, D5)
  - `scripts/openbao-init.sh`, policy en Git, paso en `platform-up` y target `unseal`.
  - Verificar: OpenBao `Ready` y la app `Healthy`. `~/.kruzer/local/openbao-init.json` (600). La salida no contiene keys ni tokens (grep). Un segundo run no cambia nada. `multipass restart kruzer` → `make unseal` → `Ready`. Existen KV v2, Kubernetes auth, la policy, el role y las rutas de seed (sin mostrar valores).

- [x] **T12 — External Secrets Operator** (§8)
  - `platform/external-secrets/values.yaml` y app (wave -1).
  - Verificar: CRDs instalados. Pods `Ready`. App `Synced`/`Healthy`.

- [x] **T13 — `ClusterSecretStore` neutro** (§8)
  - Chart local `platform/secret-stores/` (provider según `backend`; en esta fase solo se implementa `openbao`), override local y app (wave 0).
  - Verificar: `kubectl get clustersecretstore platform-secrets` → `Ready=True`. `helm template` con `backend: aws-secrets-manager` falla con "backend no implementado" (no se escribe a medias). App `Healthy`. Nota: `Ready` (store validated) no prueba por sí solo que ESO se loguee en OpenBao; la prueba de punta a punta es T14.

- [x] **T14 — Ejemplo de External Secrets** (§8, criterio 7)
  - `platform/secrets-demo/` (namespace `kruzer-demo`, `ExternalSecret` contra `platform-secrets`, refresh de 1m) y app (wave 1).
  - Verificar: existe el Secret `kruzer-demo/example`. Un valor nuevo en OpenBao se refleja en menos de 2 min (comparación por hash).

- [x] **T15 — kube-prometheus-stack y Grafana con External Secrets** (§9, criterios 6 y 8)
  - `platform/monitoring/values.yaml`, override local (sin persistencia, retención de 1 día), `ExternalSecret` de `grafana-admin` y app (wave 1).
  - Verificar: login en `http://grafana.<IP>.nip.io` (contraseña con `make grafana-password`, al portapapeles). Dashboards con datos. Prometheus y Alertmanager por el ingress. **Criterio 6**: commit que cambia un valor de Grafana → se ve por la API sin correr comandos.

## De punta a punta

- [x] **T16 — `make up` / `make down` completos** (§6)
  - `make up`, `make down` y `make verify` existen desde T8 (adelantados) y crecen con cada tarea. Acá se completan: paso de OpenBao en `make up`, `make argocd-password` y `make grafana-password` (pbcopy) y `urls` con todas las UIs.
  - Verificar: `make up` dos veces seguidas sin errores ni cambios (**criterio 3**). Con la VM apagada, `make up` la prende, hace el unseal y deja todo `Healthy`. `make platform-up` solo (con la infra ya arriba) también funciona.

- [x] **T17 — Revisión de `make verify`** (§12)
  - `scripts/verify.sh` ya existe y cubre cada tarea. Acá se revisa que cubra todos los criterios de aceptación medibles y que también detecte fallas.
  - Verificar: todo ✔. Pruebas negativas: borrar un recurso que Argo CD no repara (por ejemplo, el Secret del repo) → ✘, y `make up` lo repara → ✔. Escalar un deployment a 0 → Argo CD lo restaura (self-heal) y `verify` queda en ✔.
  - Resultado:
    - Mapa criterio → check en la cabecera de `verify.sh`. Los criterios 1, 2, 3 y 12 son pruebas de proceso (T16, T19).
    - Checks nuevos: sync automático (prune + self-heal) en todas las apps (criterios 5 y 6); gitleaks del historial y CI en verde del commit que corre Argo CD (criterio 9); material sensible fuera del repo con permisos 600 y nada sensible trackeado (criterio 10); imágenes en ejecución con tag fijado (criterio 11).
    - Negativa "sellar OpenBao" → 11 ✘ en cascada. **Encontró un bug**: después del unseal, ESO seguía en backoff exponencial (hasta ~16 min) y `secrets-demo` quedaba `Degraded`. Arreglo: `openbao-init.sh`, después de un unseal, espera el store y pide un resync inmediato (anotación `force-sync` de ESO).

- [x] **T18 — README** (spec §6)
  - Requisitos, las dos capas y sus comandos (`up`, `down`, `infra-*`, `platform-*`), unseal y reinicio de la VM, URLs y credenciales (sin imprimirlas), estructura, cómo cambiar la config, cómo se sumaría un entorno nuevo (EKS: qué archivos crear) y troubleshooting (nip.io, OpenBao sellado, cambio de IP, memoria).
  - Verificar: lo revisa Juank. Se prueba en T19 siguiendo solo el README. Hecho: comandos, links y overrides de env comprobados (por ejemplo, `make up VM_MEMORY=8G` llega al script); pendiente la revisión de Juank y la prueba de T19.

- [x] **T18b — Documentación por tema** (pedido de Juank: vienen más fases y el README iba a crecer)
  - `README.md` corto y estable (qué es, requisitos, 5 comandos, mapa de la documentación). El detalle va en `docs/`: `getting-started.md`, `operations.md`, `configuration.md`, `secrets.md` y `troubleshooting.md`. Cada fase suma o amplía un documento en vez de agrandar el README. Queda listo para TechDocs (Backstage, fase 1): solo faltará un `mkdocs.yml`.
  - `make lint` comprueba que los links relativos de todos los `.md` (archivos y anclas) existan.
  - Verificar: los 16 temas del README anterior están en los documentos nuevos. El comando de CLI de `docs/secrets.md`, tal como está escrito, escribe un valor y llega al Secret. El lint detecta un link roto y un ancla inexistente en un archivo de prueba.

- [x] **T19 — Aceptación final** (criterios 1-12)
  - `make down` → `make up` desde cero siguiendo el README → `make verify`.
  - Verificar: criterios 1-4 y 7-8 por `verify` y la UI de Argo CD. Criterio 2 por el ciclo down/up. Criterio 9: gitleaks sobre todo el historial y CI en verde. Criterio 10: `grep` del repo sin valores sensibles. Criterio 11: lint de versiones. Criterio 12: el README alcanzó. Actualizar `plan.md` con los desvíos encontrados.
  - Resultado (2026-12-01):

    | # | Criterio | Resultado |
    |---|---|---|
    | 1 | `make up` desde cero sin pasos manuales | ✔ 8 min 51 s, VM nueva con otra IP (`.6`), unseal automático |
    | 2 | `make down` destruye y `make up` recrea | ✔ VM y material del clúster borrados (deploy key conservada), recreado completo |
    | 3 | `make up` idempotente | ✔ snapshot antes/después de un segundo `make up`: sin diferencias |
    | 4 | Todas las apps `Synced`/`Healthy` | ✔ 9 apps (`verify`) |
    | 5 | Argo CD se gestiona a sí mismo | ✔ `verify` (dueño de sus recursos, sync automático); cambio real probado en T7 (132 s) |
    | 6 | Un cambio en Git se refleja solo | ✔ `verify` (Grafana corre el valor de Git, sync automático en todas las apps); cambio real probado en T15 (197 s) |
    | 7 | Ejemplo de External Secrets | ✔ `verify`: valor nuevo en OpenBao → Secret (comparación por hash) |
    | 8 | Grafana por ingress, login, dashboards con datos | ✔ `verify` |
    | 9 | gitleaks limpio y CI en verde | ✔ 37 commits sin hallazgos; CI verde en `8f5a82a` |
    | 10 | Nada sensible en el repo | ✔ root token, unseal key, contraseñas de Grafana y Argo CD, deploy key y clave del kubeconfig: 0 coincidencias en el árbol y en todo el historial |
    | 11 | Versiones fijadas | ✔ `lint` (fuentes y 16 imágenes renderizadas) y `verify` (imágenes en ejecución) |
    | 12 | El README alcanza | ✔ con salvedad: se siguió solo el README (`check-tools`, `hooks`, `up`, `verify`), pero en la misma máquina, con las herramientas y `gh auth` ya configurados. Falta la prueba con otra persona o en una máquina limpia |

  - Hallazgo en T19: el check de la policy de OpenBao falló al azar (`grep -q` + `pipefail` → SIGPIPE). Corregido en todos los checks; 3 corridas seguidas de `verify` con 55 ✔.
