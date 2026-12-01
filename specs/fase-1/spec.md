# Fase 1 — Plataforma mínima: portal, template y MCP

## Objetivo

Que Kruzer tenga su **portal (Backstage)**, un **template de servicio en Go "agent-ready"** y el **MCP de la plataforma v1**. Al terminar, una persona desde la UI, o un agente vía MCP, puede crear un servicio nuevo que queda con su repo, su CI y deployado por Argo CD.

## Por qué

- Es la primera vez que Kruzer **produce software**: el template es el molde de la fábrica, y su calidad define la de todo lo que se cree después.
- El MCP de la plataforma es lo que va a usar el primer agente en la fase 2. Tiene que existir y funcionar antes.
- Aplica el principio "dos interfaces, una sola plataforma": crear un servicio desde la UI y desde el MCP usa la misma acción.

## Lo que ya existe (fase 0) y hay que respetar

La fase 1 se construye sobre las convenciones de la fase 0 (ver `specs/fase-0/plan.md` y `docs/`):
- **Dos capas con contrato**: nada de esta fase toca la capa de infra. Todo lo nuevo es plataforma (apps de Argo CD) y no puede depender de RKE2 (`make lint` lo controla).
- **Cada componente nuevo** (CloudNativePG, Postgres del portal, Backstage) es una Application en `apps/templates/` con toggle `enabled`, values comunes en `platform/<componente>/values.yaml` y overrides en `clusters/local/overrides/`. Versiones en `clusters/local/values.yaml`.
- **Secrets por `platform-secrets`**, con rutas `platform/<namespace>/<nombre>` (por ejemplo, `platform/backstage/github-oauth`). Los servicios que cree el template usan `services/<servicio>/<nombre>`: hay que **extender la policy de OpenBao** para esa ruta y documentarlo.
- **Carga de secrets nuevos sin pasar por Git ni por el chat**: los valores que provee Juank (client secret de la OAuth App, clave privada de la GitHub App) se cargan a OpenBao con un target del Makefile que los lee de un archivo local o de stdin, sin imprimirlos, como en `docs/secrets.md`. Los que se pueden generar (token del MCP, contraseña de Postgres) los genera el bootstrap.
- **Registry**: el owner y el registry (GHCR) se suman a `clusters/local/values.yaml`, el único lugar donde se definen (pendiente previsto en el plan de la fase 0).
- **Imágenes multi-arch** (arm64 en local, Graviton en EKS): el CI de `kruzer-portal` y el del template construyen al menos `linux/arm64`, idealmente multi-arch.
- **Hábitos**: `make verify` crece en cada tarea, el CI en verde es parte del cierre de cada tarea, los checks esperan a que la app raíz esté en el último commit, y los scripts corren en bash 3.2 (macOS) y en Linux.
- **Docs**: los `docs/` por tema se publican en TechDocs; se agrega lo de esta fase en el doc que corresponda (por ejemplo, cómo crear la OAuth App y la GitHub App en `getting-started.md` u `operations.md`).

## Repos involucrados

- **`kruzer-portal`** (nuevo, privado): la app de Backstage (código, configuración, plugins, templates y acciones propias), su `Dockerfile` y su CI, que publica la imagen en GHCR.
- **`kruzer-platform`** (existente): el deploy del portal (app de Argo CD, values, Postgres, secrets vía External Secrets e ingress) y lo necesario para deployar los servicios que se creen.
- **Repo de prueba** creado por el template durante la verificación (se puede borrar después).

## Alcance

1. **Backstage (`kruzer-portal`)**
   - App creada con el scaffolding oficial, con el **nuevo backend system**, versión fijada.
   - **Login con GitHub** (OAuth). Sin Keycloak en esta fase.
   - **Catálogo** con descubrimiento de `catalog-info.yaml` en los repos de la cuenta de GitHub. Registrar al menos `kruzer-platform` y `kruzer-portal`.
   - **TechDocs** funcionando para los repos de la plataforma (alcanza con el generador y el publisher locales).
   - **Plugins**: Kubernetes (ver los pods de un servicio) y Argo CD (ver el estado de sync del servicio). Link a Grafana desde la página del servicio.
   - **Página de inicio** con accesos a Argo CD, Grafana y OpenBao.
   - CI en GitHub Actions: lint, tests, build de la imagen y push a GHCR con tag inmutable (por ejemplo, el SHA). gitleaks igual que en `kruzer-platform`.
2. **Deploy del portal (`kruzer-platform`)**
   - **Postgres para Backstage con CloudNativePG** (operador deployado por Argo CD). Es la base del futuro "Postgres como servicio de la plataforma"; no usar las imágenes de Bitnami.
   - Backstage deployado por Argo CD, expuesto por Traefik con un hostname nip.io, con todos sus secrets (OAuth, GitHub App, base de datos y token del MCP) vía External Secrets desde OpenBao.
   - Pull de imágenes privadas de GHCR resuelto con un secret gestionado por External Secrets.
   - `make verify` extendido con los checks de esta fase.
3. **Integración con GitHub: una GitHub App `kruzer`**
   - La usan Backstage (catálogo, scaffolder para crear repos) y Argo CD (credenciales para leer los repos privados de los servicios), con permisos mínimos.
   - Su clave privada vive en OpenBao, nunca en Git.
   - La deploy key de `kruzer-platform` de la fase 0 puede quedar o migrarse a la App; decidirlo en el plan.
4. **Template "Servicio Go" agent-ready**
   - Crea un repo privado con:
     - un servicio HTTP en Go mínimo: endpoint de ejemplo, `/healthz`, `/readyz` y `/metrics` de Prometheus;
     - tests y lint;
     - **un comando de verificación único** (por ejemplo, `make verify`) que corre lint y tests;
     - `Dockerfile` (imagen sin root, sin secrets adentro);
     - CI en GitHub Actions: verify, build, push a GHCR y actualización del tag de la imagen para el deploy;
     - **`AGENTS.md`** con cómo trabajar en el repo (comandos, convenciones y reglas de seguridad de la capa base);
     - `.gitignore`, hook de gitleaks y job de gitleaks en el CI;
     - `catalog-info.yaml` (owner, sistema y links a Argo CD y Grafana);
     - manifests de Kubernetes con un pod endurecido (no root, filesystem de solo lectura, sin token de service account, límites de recursos), Service, Ingress y ServiceMonitor;
     - **opcional (parámetro del template)**: endpoint `/mcp` embebido.
   - **Queda deployado automáticamente por Argo CD** en el clúster local, sin pasos manuales (el mecanismo lo define el plan; por ejemplo, un ApplicationSet en `kruzer-platform`, o un PR que el template abre en `kruzer-platform`).
   - El servicio aparece en el catálogo con su estado de Kubernetes y de Argo CD.
5. **MCP de la plataforma v1**
   - Plugin `@backstage/plugin-mcp-actions-backend`, con las acciones expuestas como tools en `/api/mcp-actions/v1` (Streamable HTTP).
   - Tools de la v1:
     - `find_service`: buscar un servicio en el catálogo y obtener su repo, owner y stack;
     - `get_service_docs`: docs y dependencias de un servicio;
     - `get_deploy_status`: estado de sync y salud en Argo CD;
     - `list_templates`: templates disponibles;
     - `create_service`: crear un servicio desde un template, **con dry-run** primero.
   - Reutilizar las acciones que Backstage ya trae (por ejemplo, las del catálogo) y escribir como plugin propio en `kruzer-portal` solo las que falten.
   - **La UI y el MCP usan la misma acción** para crear un servicio.
   - Acceso para clientes MCP (Claude Code local) con un token de acceso externo de Backstage, guardado en OpenBao y fuera del repo.

## Fuera de alcance

- Keycloak, SSO y roles (fase 4). En esta fase el único usuario es Juank, con login de GitHub.
- Agentes, LiteLLM y bot de Slack (fase 2).
- Templates de frontend u otros lenguajes, y servicios de datos para los servicios creados (Postgres, colas y cache como servicio). Solo el Postgres del propio Backstage.
- Entornos de preview, staging y producción (EKS).
- Acciones del MCP de deploy y release, y cualquier acción solo para humanos.
- TLS con certificados reales.

## Supuestos (confirmar antes de aprobar el plan)

| Supuesto | Valor propuesto |
|---|---|
| Cuenta de GitHub | La cuenta personal; repos privados |
| Workspace de Claude Code | Una carpeta con `kruzer-platform` y `kruzer-portal` clonados lado a lado |
| Capacidad | La VM actual (10 GB, ~5,5 GB en uso) alcanza: se estima +1,5–2 GB para Backstage, CloudNativePG y Postgres. Medirlo y dejarlo documentado |
| Hostname del portal | `portal.<IP-de-la-VM>.nip.io` |

## Criterios de aceptación

1. `make up` desde cero levanta también el portal, sin pasos manuales nuevos (salvo los documentados para crear la OAuth App y la GitHub App, una sola vez).
2. **Login con GitHub** en el portal funciona.
3. El catálogo muestra `kruzer-platform` y `kruzer-portal`, con su TechDocs renderizado.
4. **Crear un servicio desde la UI** con el template Go produce, sin intervención: el repo con todo lo del alcance, el CI en verde, la imagen en GHCR y el servicio **deployado por Argo CD, `Synced` y `Healthy`**, respondiendo por su ingress.
5. El servicio creado aparece en el catálogo con sus pods (plugin de Kubernetes) y su estado de Argo CD, y Prometheus scrapea su `/metrics`.
6. **Un cambio en el servicio** (commit en `main`) termina deployado automáticamente con la nueva imagen.
7. En el repo del servicio, `make verify` (o el comando definido) pasa, y el `AGENTS.md` explica cómo trabajar ahí.
8. **Desde Claude Code local, conectado al MCP de la plataforma**: `find_service` encuentra el servicio creado, `get_deploy_status` devuelve su estado real, y `create_service` (con dry-run y luego real) crea un segundo servicio que también termina deployado.
9. Crear desde la UI y desde el MCP pasa por la misma acción del backend.
10. **Ningún secret en Git** en ninguno de los repos (incluido el repo generado): gitleaks limpio en todo el historial.
11. El Postgres de Backstage lo gestiona CloudNativePG, y los datos sobreviven a un reinicio del pod de Backstage.
12. Versiones fijadas en todo, y la estructura multi-entorno de la fase 0 se respeta (nada nuevo depende de RKE2 en la base).
13. `make verify` incluye los checks de esta fase y pasa en verde.

## Preguntas para resolver en el plan

- Mecanismo de deploy de los servicios creados: ApplicationSet (¿qué generator?) vs PR del template a `kruzer-platform`. Dónde viven los manifests del servicio (en su repo o en `kruzer-platform`) y cómo se actualiza el tag de la imagen.
- Permisos mínimos de la GitHub App y si reemplaza a la deploy key de la fase 0.
- Qué acciones del MCP ya existen en Backstage y cuáles hay que escribir.
- Cómo se autentica el cliente MCP local y dónde se guarda su token.
- TechDocs: generador y publisher locales vs en el CI.
- Orden de sync waves sobre las existentes (-3 a 1): por ejemplo, CloudNativePG → cluster de Postgres → Backstage.
- Cómo pasa la GitHub App a ser la credencial de Argo CD para los repos de los servicios (y si reemplaza a la deploy key de `kruzer-platform`), sin romper la idempotencia de `make up`.
