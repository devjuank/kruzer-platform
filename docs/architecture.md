# Kruzer — AI Software Factory

**Kruzer** es una AI software factory: una plataforma donde personas y agentes de AI construyen, despliegan y operan software por el mismo camino. Las personas llevan el timón: definen la intención y mantienen el control de la plataforma; los agentes ejecutan.

El nombre viene del Battlecruiser de StarCraft, la nave capital y centro de mando.

## Objetivo
Construir una AI software factory propia sobre una plataforma de desarrollo (IDP): los agentes crean servicios desde templates, abren PRs, los revisan y los mantienen, sobre la misma plataforma que usan las personas. Se basa en lo que ya funciona en las big tech (Stripe, Ramp, Spotify, Duolingo, Coinbase, Uber, OpenAI, Vercel) y se construye solo lo que sea útil.
- **Primer caso de uso**: crear y revisar PRs desde Slack.
- **Evolución**: ganar autonomía de forma gradual, hasta que un pedido termine en un servicio funcionando con mínima intervención humana.
- **Qué produce**: software (frontends, backends, APIs, workers). Las bases de datos, colas y caches son recursos que la plataforma provee a ese software.

## Consensos de la industria (lo que tenemos claro)
1. **Slack es la puerta de entrada principal.** También hay web, CLI, tickets y CI (por ejemplo, un test flaky genera un ticket que dispara al agente).
2. **Agentes en background, unattended.** Reciben una tarea y devuelven un PR. Sin humano mirando durante el run.
3. **Sandbox aislado por run.** VM, pod o sandbox efímero, sin acceso a producción ni a datos reales, con egress controlado. La seguridad viene del aislamiento, no del prompt.
4. **Entornos precalentados.** Repos clonados, dependencias instaladas y caches calientes listos de antemano (Stripe apunta a menos de 10 s; Ramp regenera snapshots cada 30 min).
5. **Nadie escribe el loop del agente desde cero.** Se usa un harness existente (Claude Agent SDK, goose, OpenCode, Codex) y se invierte en todo lo de alrededor.
6. **Las tools van por MCP, a través de un gateway central** (como Toolshed en Stripe) con subconjuntos por agente y bloqueo de acciones destructivas.
7. **Los modelos van por un LLM gateway**: costos, budgets y abstracción del proveedor.
8. **El contexto vive en cada repo**: reglas, AGENTS.md o skills, mantenidos por el equipo dueño del código.
9. **Verificación determinística**: lint, tests y CI, con un tope de iteraciones (Stripe usa 2 vueltas de CI y después escala a un humano).
10. **Review humano antes del merge** (hoy es lo habitual, por ejemplo en Stripe). Nuestra plataforma apunta a más autonomía: ver "Política de autonomía".
11. **Separar la definición del agente de su ejecución**: un registry o spec (nombre, owner, prompt, modelo, MCPs, output) más un orquestador durable (Temporal en Duolingo).
12. **Métrica de éxito**: % de PRs mergeados hechos por agentes, y evals sobre artefactos (diffs), no solo sobre el texto.

## Decisiones tomadas
- **Runtime: Kubernetes** (como Spotify), porque es lo más agnóstico. Cada run es un Job o pod efímero.
- **Entrada: Slack.**
- **Primer caso: PR desde Slack, más review de PRs sobre el mismo runtime.**
- **Observabilidad: OpenTelemetry** (convenciones GenAI) como estándar de instrumentación. El backend queda intercambiable.
- **Plataforma (IDP): Backstage** como portal, catálogo de servicios (`catalog-info.yaml`), templates (scaffolder) y TechDocs. Se deploya en el clúster de K8s con Helm vía Argo CD, con Postgres y login con GitHub (GitHub App).
  - Base existente: un clúster de K8s, Argo CD, Grafana y CI/CD. Backstage se conecta a eso con plugins (Kubernetes, Argo CD, Grafana, GitHub Actions); no lo reemplaza.
  - Lo propio (el diferencial) va en el **MCP de la plataforma** (como plugin de Backstage o servicio aparte que lee el catálogo) y en el **runtime de agentes**.
  - Templates propios a escribir: por ejemplo, un servicio en Go y un frontend.
- **Clúster: RKE2** (en una VM local para empezar, cerca de producción). Destino probable en producción: EKS. Las diferencias entre entornos (storage, load balancer, IAM) se guardan en overlays por entorno.
- **Ingress: Traefik upstream (chart oficial, vía Argo CD) en todos los entornos.** En RKE2 se desactiva el ingress incluido (`ingress-controller: none`), porque se configura con recursos propios de RKE2 que no existen en EKS. En local usa hostPort; en EKS, un Service LoadBalancer detrás de un NLB. Solo cambian los values.
- **CNI: Cilium**, en local (`rke2-cilium`) y en EKS. Permite network policies por dominio (FQDN) de forma nativa, que es lo que necesita el aislamiento de los agentes, y trae Hubble.
- **Storage**: local-path-provisioner en local (toggle por entorno); EBS CSI como addon en EKS.
- **Versión de Kubernetes alineada con EKS** (1.36) y **arm64 en todos lados**: Apple Silicon en local y Graviton en EKS. Las imágenes propias se construyen multi-arch.

- **Harness de los agentes de background: agnóstico, con Claude Code por defecto.**
  - El harness corre adentro del pod y el runtime es todo lo de afuera. El runtime no sabe qué harness corre.
  - **Contrato del adaptador**: el runtime le pasa al pod la tarea, el repo y las credenciales, y espera de vuelta un branch con los cambios (más estado y logs). Cada harness (Claude Code, OpenCode, goose, Codex) tiene un adaptador chico que cumple ese contrato.
  - Cada definición de agente indica `harness` (default: Claude Code en modo headless) y `model`. El modelo pasa por el LLM gateway (LiteLLM).
  - Portabilidad: tools por MCP y contexto en el `AGENTS.md` de cada repo, así cambiar de harness no obliga a rehacer el contexto.

- **Orquestación de runs: Temporal** (open source, se instala con Helm vía Argo CD).
  - Por qué: un run de agente es largo y tiene varios pasos (crear el pod, trabajo del agente, PR, espera de CI, corrección, aviso). Una cola reintenta el mensaje entero desde cero, con riesgo de trabajo repetido o PRs duplicados. Temporal guarda el estado de cada paso y retoma desde el último completado.
  - Lo usa Duolingo. Otras empresas resuelven lo mismo con orquestadores propios (blueprints en Stripe, Fleetshift en Spotify), Step Functions o Argo Workflows.
- **Colas como servicio de la plataforma** (estilo Fury): **RabbitMQ**, con operador oficial de K8s, deployado vía Argo CD. Cualquier servicio pide su cola desde un template de Backstage. Es para mensajería de servicios en general; no reemplaza a Temporal en los flujos de agentes (Temporal trae sus propias colas internas).
  - Guía de comunicación entre servicios:
    1. **Respuesta inmediata**: HTTP o gRPC directo, sin cola.
    2. **Trabajo en segundo plano** (mandar un mail, procesar un archivo): RabbitMQ. Cada mensaje lo procesa un consumer y desaparece. Tiene reintentos y dead-letter queues.
    3. **Eventos que les interesan a varios servicios** ("se creó un servicio nuevo"): Kafka. Es un log persistente que cada consumer lee a su ritmo, con replay y gran volumen. **No va ahora**; se suma cuando haya eventos que muchos servicios necesiten leer.
    4. **Flujos largos de varios pasos** (runs de agentes): Temporal.
  - NATS JetStream quedó descartado: es más liviano, pero no da una ventaja clara para este caso.

- **AI proxy: LiteLLM, como un servicio más de la plataforma.**
  - Es la única puerta para todas las llamadas a modelos, de devs y de agentes. Nadie usa keys directas de los proveedores.
  - Se deploya con Argo CD en el clúster, con su propio Postgres para las keys y el registro de gastos.
  - Cada equipo y cada agente tiene una key virtual con budget mensual y rate limits.
  - Permite cambiar de modelo o de proveedor sin tocar a los clientes.
  - Tokens, costos y traces van por OpenTelemetry a Grafana, como el resto.

- **Secrets: External Secrets Operator (ESO) como capa agnóstica.**
  - Los servicios solo leen Secrets normales de K8s (env o archivo); nunca llaman al backend. ESO lee del backend y mantiene el Secret actualizado.
  - Backend: **OpenBao** en local (el fork open source de Vault, bajo la Linux Foundation); **AWS Secrets Manager** en producción (con rotación). Para migrar se cambia un solo recurso (el SecretStore) y se copian los valores. Hay que usar los mismos nombres y rutas en ambos backends.
  - **GitHub Secrets solo para CI** (el clúster no puede leerlos).
  - **Self-service desde Backstage**: un formulario donde el dev elige el servicio, el nombre y el valor. La plataforma lo escribe en el backend, en la ruta de ese servicio, y genera el `ExternalSecret` en el repo de GitOps.
  - Reglas: el valor nunca pasa por Git ni por un chat. Los agentes pueden pedir que exista un secret, pero nunca ver ni cargar el valor.

- **Identidad de personas: Keycloak** (open source, CNCF, de Red Hat; reescrito sobre Quarkus en 2022).
  - Un solo usuario y un solo login (SSO) para todo. Keycloak delega el login en GitHub.
  - Todos los servicios se conectan por OIDC: Backstage, Grafana, Argo CD, la UI de Temporal, LiteLLM y RabbitMQ.
  - Roles definidos una vez en Keycloak (**admin, developer, manager**). Cada servicio los traduce a sus permisos (por ejemplo, un developer en Argo CD puede ver y sincronizar, pero no borrar).
  - **Backstage hace de portal de entrada**, con accesos de un clic a cada herramienta (estilo Okta).
  - Por qué Keycloak: es el estándar open source (lo usan CERN, Cisco, Bosch, Zalando y otros). Alternativas evaluadas: Zitadel (Go, moderno, menor adopción), Ory (Go, modular, más trabajo de armado), Authentik (portal lindo, empresas medianas) y Dex (solo un puente). Como todo pasa por OIDC, cambiar de proveedor (por ejemplo, a Okta) no toca a los servicios.

## Estado de las fases
| Fase | Estado | Notas |
|---|---|---|
| 0. Base | **Terminada (2026-12-01)** | 20 tareas, 12 criterios cumplidos. `make up` desde cero en ~9 min, sin pasos manuales e idempotente; `make verify` con 55 checks; gitleaks limpio en todo el historial. Detalle en `kruzer-platform/specs/fase-0/plan.md` §14 |
| 1. Plataforma mínima | En spec | Backstage, template Go agent-ready, MCP de la plataforma v1 |

### Decisiones de arquitectura tomadas en la fase 0
Detalle en `kruzer-platform/specs/fase-0/plan.md` y `kruzer-platform/docs/`.
- **Dos capas con un contrato.** La capa de **infra** crea el clúster (hoy `infra/rke2-local/`; en el futuro `infra/eks/` con Terraform/OpenTofu) y deja en `~/.kruzer/<env>/` un `kubeconfig` y un `cluster.yaml` (dominio e IP de ingress). La capa de **plataforma** (bootstrap + Argo CD) solo lee ese contrato y no sabe si el clúster es RKE2 o EKS. Sumar EKS es escribir una capa de infra nueva que cumpla el contrato, más `clusters/eks/`.
- **Configuración por entorno**: `clusters/<env>/infra.yaml` (VM, RKE2, CNI), `clusters/<env>/values.yaml` (repo, versiones, componentes prendidos) y `clusters/<env>/overrides/<componente>.yaml`. Los values comunes viven en `platform/<componente>/values.yaml`.
- **App of apps** (`apps/`): una Application de Argo CD por componente, con un toggle `enabled`. Argo CD se gestiona a sí mismo y espera la salud de las apps hijas (sync waves reales).
- **Secrets**: un único `ClusterSecretStore` neutro, **`platform-secrets`**. Ningún `ExternalSecret` nombra el backend. Rutas: `platform/<namespace>/<nombre>` para la plataforma y `services/<servicio>/<nombre>` para los servicios (mismas rutas en OpenBao y en AWS Secrets Manager).
- **OpenBao** (solo local): standalone con **pebbledb**, 1 key share, init y unseal automatizados por script. Las keys y el root token quedan en `~/.kruzer/local/`.
- **Lint de portabilidad**: `make lint` falla si aparece algo específico de RKE2 o de Multipass fuera de `infra/`, y si hay una imagen o un chart sin versión fijada.
- **Documentación por tema en `docs/`** (getting-started, operations, configuration, secrets, troubleshooting), lista para TechDocs.

### Aprendizajes de la fase 0
- **Hábitos que funcionaron**: `make verify` desde temprano y creciendo por tarea; el CI en verde como parte del cierre de cada tarea; idempotencia estricta.
- **Compatibilidad**: los scripts corren en macOS (bash 3.2, sin `mapfile`) y en Linux (el CI).
- **Bug sutil**: `grep -q` después de un pipe, con `pipefail`, puede hacer fallar un check al azar.
- **ESO**: después de un sellado de OpenBao reintenta con backoff de hasta ~16 min; tras el unseal hay que forzar el resync.
- **Argo CD** consulta Git cada 2-3 min: los checks tienen que esperar a que la app raíz esté en el último commit.
- La IP de la VM cambia al recrearla; todo se ajusta solo con nip.io y el contrato.
- **Capacidad**: la Mac tiene 16 GB, la VM 10 GB y la fase 0 usa ~5,5 GB. Backstage + Postgres (fase 1) entra; LiteLLM y los pods de agentes (fase 2) entran justo; Temporal, Langfuse (con ClickHouse), Loki y Tempo (fase 3) **no entran**. Decisión pendiente **antes de la fase 2**: perfil liviano, o un entorno de desarrollo en la nube.
- **Root token de OpenBao**: hoy queda en `~/.kruzer/`. Buena práctica: revocarlo después del bootstrap y regenerarlo solo cuando haga falta. Revisar en la fase 4.
- Siguen fuera de alcance: TLS, persistencia de métricas y backups.

## Entornos
| Entorno | Dónde | Para qué | Cuándo |
|---|---|---|---|
| **Local** | RKE2 en una VM con Multipass | Desarrollar la plataforma; los servicios que se construyen también se pueden deployar ahí | Fase 0 |
| **Staging** | EKS | Probar cambios en condiciones de producción antes de promover | Cuando haya algo productivo que proteger |
| **Producción** | EKS | Servicios reales | Cuando haya servicios para usuarios |

- **El repo se diseña para varios entornos desde la fase 0**: una base común y overlays o values por entorno. Lo que cambia entre entornos se aísla ahí y la base no asume nada de RKE2.
- **Diferencias esperadas entre local y EKS**, que cada fase tiene que tener en cuenta:
  - **Secrets**: OpenBao en local; AWS Secrets Manager en EKS (mismo External Secrets y mismas rutas).
  - **Identidad en la nube**: no existe en local; EKS Pod Identity en EKS.
  - **Ingress y DNS**: Traefik upstream con hostPort y nip.io en local; Traefik detrás de un NLB, con dominio real y cert-manager (o ACM), en EKS.
  - **Storage**: local-path-provisioner en local; EBS CSI en EKS.
  - **Bases de datos** (desde la fase 1): Postgres en el clúster en local; RDS o Postgres con operador en EKS (por decidir).
  - **Object storage** (Loki, Langfuse, conversaciones de agentes): a decidir en local; S3 en EKS.
  - **Aislamiento de agentes** (fases 2 y 4): gVisor necesita configurar los nodos (en EKS, con AMIs o node groups dedicados), y las network policies las resuelve Cilium, elegido como CNI en ambos entornos (incluye políticas por dominio). Kata con Firecracker en AWS requiere instancias bare metal.
- **Riesgo**: local y EKS nunca son idénticos. Por eso staging existe en EKS y no en local.
- **Costo**: EKS cobra el control plane por clúster más los nodos; staging y producción duplican ese costo. Se crean solo cuando haga falta.

## Plan de la base (infra)
Principio: el Makefile solo crea el clúster y hace el bootstrap. Todo lo demás lo deploya **Argo CD por GitOps** desde un repo.
1. **Clúster RKE2 + Cilium** (capa de infra, Makefile). El ingress incluido en RKE2 se desactiva.
2. **Argo CD** (bootstrap con `helm template`, después se gestiona a sí mismo), y Traefik upstream vía Argo.
3. **External Secrets Operator + OpenBao** vía Argo, para el token o la GitHub App y las credenciales.
4. **Prometheus + Grafana** vía Argo (kube-prometheus-stack). Tempo y el OTel Collector se suman después.
5. **Keycloak** vía Argo (con su Postgres), con GitHub como proveedor de login.
6. **Backstage + Postgres** vía Argo, con login por Keycloak (OIDC) y GitHub App.
- Registry de imágenes: GitHub Container Registry (GHCR).

- **Referencias open source a evaluar antes de construir el runtime**: OpenHands (MIT, corre en Docker/K8s, triggers desde Slack/GitHub/Jira, soporta varios harness), Open SWE (LangChain, patrones de los agentes internos de las big tech) y kagent (agentes nativos de K8s, más orientado a ops).
- **Principio: open source y self-hosted primero, siempre que sea posible.** No es un dogma: se aceptan costos cuando traen mucho beneficio (por ejemplo, la infra de AWS al pasar a producción, o una herramienta paga que ahorre mucho trabajo). Las opciones SaaS se documentan como alternativas y se evalúan caso por caso.

- **Política de autonomía: humano según el riesgo, no siempre.** El objetivo de la software factory es que los agentes resuelvan de punta a punta, y que un humano intervenga solo cuando el PR puede traer riesgo.
  - **Merge automático** (sin humano) cuando: el cambio es de bajo riesgo, pasan todos los gates (CI, tests, preview, políticas y escaneos) y el agente de review lo aprueba.
  - **Requiere humano** cuando el PR toca zonas de riesgo (auth, permisos, secrets, infra, migraciones de datos, pagos), es muy grande, crea un servicio nuevo o deploya a producción, o cuando el agente de review tiene dudas.
  - El riesgo se clasifica con reglas explícitas: un mapa de paths de riesgo (estilo `CODEOWNERS`), tamaño del diff, tipo de cambio y veredicto del review.
  - **Arrancar conservador y abrir según métricas**: % de PRs mergeados, tasa de reverts e incidentes causados por agentes. Si los números acompañan, se amplía lo que se mergea solo.
  - Requisitos para que esto sea seguro: un agente de review sólido, entornos de preview, políticas que se hagan cumplir, rollback fácil y buena observabilidad.
  - **Referencias de la industria**:
    - **OpenAI (equipo de harness engineering, post oficial de feb 2026)**: producto construido con 0 líneas escritas a mano; el review es casi todo entre agentes, los humanos pueden revisar pero no están obligados, y los agentes muchas veces mergean sus propios PRs. No describen una clasificación de riesgo: sus protecciones son mecánicas (linters propios, tests estructurales, CI). Advierten que no generaliza sin una inversión similar.
    - **OpenAI (review de seguridad)**: todo PR pasa por un review de seguridad automático que bloquea el merge sin excepción si encuentra una vulnerabilidad.
    - **OpenAI (fuente no oficial, sin confirmar)**: después del CI, review paralelo de agentes especialistas (datos, infra, cloud, seguridad) y clasificación de riesgo; las áreas de bajo riesgo pueden auto-aprobarse.
    - **Vercel (el caso mejor documentado)**: un agente clasifica el riesgo; el 58% de los PRs se mergea sin humano. Riesgo ALTO (auth, pagos, integridad de datos, seguridad, infra) siempre con humano. 671 PRs de bajo riesgo sin review y 0 reverts, misma tasa que el grupo con review. Umbral de seguridad: 1%.
    - **PagerDuty**: políticas explícitas; lo que no cubre una política sigue requiriendo humano.
  - **Diseño propuesto**:
    1. **Agente clasificador de riesgo**: reglas fijas (paths sensibles siempre ALTO) + juicio del modelo para el resto.
    2. **Reviewers especialistas en paralelo** (seguridad, infra, datos). **El de seguridad bloquea siempre.**
    3. **Modo sombra antes de habilitar**: el clasificador solo opina, se compara con la decisión humana, y el merge automático se habilita cuando la tasa de reverts sea igual a la de los PRs revisados (umbral tipo Vercel: 1%).
    4. **Gates mecánicos fuertes** (linters de arquitectura, tests estructurales, CI estricto): son lo que sostiene la autonomía.
  - **Feature flag "el agente puede aprobar"**: un campo en la definición de cada agente, **apagado por defecto**. Se trabaja en los **últimos pasos** del roadmap. Desde el principio solo se deja preparado el lugar: el campo en la definición, la protección de rama y que el agente de review comente.
  - **Orden previsto**: (1) terminar la plataforma → (2) agente de creación de PRs y agente de review en modo "solo comenta", para ayudar a crear los primeros servicios → (3) clasificador de riesgo en modo sombra → (4) habilitar el flag de aprobación en zonas de bajo riesgo según métricas.
- **Evals: Langfuse (self-hosted)** para datasets, experimentos y resultados, ya que recibe OTel y une traces con evals. Arriba de eso van **graders propios** determinísticos sobre el artefacto (diff, archivos tocados, tests y CI en verde), y un LLM como juez solo cuando el diff exacto es demasiado frágil (enfoque Duolingo).
  - Alternativas conocidas: promptfoo, DeepEval e Inspect AI (open source); Braintrust y LangSmith (SaaS).

## Observabilidad (3 niveles)
1. **Traces por run**: cada paso del agente, cada llamada al modelo y cada tool, con tokens, costo y latencia. Todo se correlaciona por `run_id` (desde el mensaje de Slack hasta el PR).
2. **Métricas de plataforma**: runs por día, duración, tasa de fallos, tiempo de arranque del sandbox, costo por equipo y por agente, uso del pool. Van a Prometheus y Grafana.
3. **Calidad**: % de PRs mergeados hechos por agentes, vueltas de CI por PR, escalados a humano y evals sobre los diffs.

Stack: instrumentación OTel → Collector (uno por nodo) → Tempo (traces) + Prometheus (métricas) + **Loki (logs)** + Grafana. Langfuse para la vista de LLM (ver abajo). Claude Code y el Agent SDK ya exportan telemetría OTel, así que hay menos instrumentación propia.

### Logs: Loki (decidido)
- **Lugar central para todos los logs**: servicios (apps, Backstage, LiteLLM, Temporal, MCP), agentes (cada run, paso por paso), infra (pods, nodos, Traefik, Argo CD) y auditoría (logins en Keycloak, cambios en Argo, quién lanzó qué agente).
- **Por qué Loki**: completa el stack de Grafana (de un trace se salta a sus logs), es barato (indexa solo etiquetas y guarda el resto comprimido en object storage), recibe OTel directo, y escala de un solo proceso en local a modo distribuido con S3 en AWS.
- **OpenSearch** solo si algún día hace falta búsqueda full-text pesada, SIEM o analítica de negocio sobre logs; se puede sumar al lado (Grafana también lo lee).
- **Cuidados**:
  - Pocas etiquetas (servicio, namespace, entorno). `run_id` y el usuario van como metadata dentro del log, no como etiqueta.
  - Las conversaciones completas de los agentes no van en Loki: se guardan en object storage y el log deja la referencia.
- **Ingesta**: el mismo OTel Collector (DaemonSet) junta los logs de todos los pods y los manda a Loki.

### Observabilidad de LLM y agentes (equivalente a Datadog LLM Observability)
| Datadog LLM Observability | En nuestra plataforma |
|---|---|
| Traces de LLM y agentes | Langfuse (+ Tempo para el trace de infra) |
| Tokens, costo, latencia, errores | LiteLLM → Prometheus/Grafana y Langfuse |
| Evaluaciones de calidad | Langfuse (scores, LLM-as-judge, datasets) |
| Prompts y respuestas | Langfuse |
| Alertas | Grafana |
| Correlación con logs e infra | Grafana: Tempo + Loki + Prometheus |

- **LiteLLM**: registra cada llamada (tokens, costo, latencia, errores, rate limits, modelo) por key, equipo y agente. Exporta métricas a Prometheus (dashboards y alertas de budget y errores) y manda cada llamada a Langfuse.
- **Langfuse (self-hosted)**: traces de cada run (llamadas al modelo, tools y MCPs, con prompts, respuestas, tokens y costo por paso), sesiones por usuario, costos, scores de calidad (evals, LLM-as-judge, 👍/👎 desde Slack) y versionado de prompts.
- **Métricas de RAG** (recall@k, precisión del contexto, fidelidad): se miden con evals sobre un dataset y se guardan como scores en Langfuse. Se detalla con el RAG.
- **Grafana**: dashboards y alertas operativas (runs, duración, fallos, costo por equipo) y de calidad (% de PRs mergeados, vueltas de CI).
- **Cuidados**:
  - Los prompts contienen código y a veces datos sensibles: definir la retención, enmascarar secrets y limitar el acceso a Langfuse con Keycloak.
  - Langfuse self-hosted necesita Postgres, ClickHouse, Redis y object storage: es otro componente a operar con Argo.

## Principio: dos interfaces, una sola plataforma (UI y MCP)
- **Las personas dirigen y los agentes ejecutan.** Los developers trabajan mucho con prompts: en local con Claude Code y el harness, o desde Slack, y hay agentes haciendo el trabajo sobre la misma plataforma.
- **Pero una persona siempre tiene que poder operar Kruzer desde la UI (Backstage)**, sin depender de un agente: crear servicios, configurar deployments, hacer deploys y releases, gestionar permisos, ver y controlar todo.
- **Las dos interfaces son importantes, y las dos llaman a la misma capa de acciones.** Cada capacidad se implementa una sola vez como acción del backend (Actions Registry de Backstage o la API de la plataforma). La UI la usa con formularios y botones, y el MCP la expone como tool. Así no hay dos lógicas que se desincronicen.
- **Quién puede hacer qué lo decide el modelo de permisos, no la interfaz.** Cada acción declara si la puede ejecutar una persona (según su rol en Keycloak), un agente (según su definición), o ambos.
- **Acciones solo para humanos** (no se exponen por MCP, o el gateway las niega a los agentes):
  - seguridad y permisos: roles, accesos, políticas, allowlists y flags de los agentes (incluido "puede aprobar");
  - valores de secrets (los agentes solo pueden pedir que exista un secret);
  - aprobar deploys a producción y releases, al menos al principio;
  - acciones destructivas: borrar servicios, bases de datos o entornos;
  - break-glass y overrides de emergencia.
- **Acciones compartidas** (UI y MCP): crear servicios desde templates, pedir recursos (DB, cola, cache), ver catálogo, docs y deploys, deployar a entornos no productivos.
- **Rol de la persona**: definir la intención (spec y criterios de aceptación), aprobar lo riesgoso, operar y controlar la plataforma, y mejorar la plataforma, el harness y los templates cuando los agentes fallan.
- No cambia la arquitectura ni las fases. El modelo de permisos por acción entra con Keycloak (fase 4); antes, todo lo sensible queda fuera del MCP.

## Principio: mismo entorno y contexto para devs y agentes
- El agente trabaja en el **mismo entorno** que un developer (mismas imágenes y toolchain). Stripe corre los minions en los mismos devboxes que usan sus ingenieros.
- Hay **una sola fuente de contexto y tools** para todos: las mismas reglas, skills, MCP gateway, LLM gateway y comando de verificación. Stripe sincroniza sus reglas de Cursor a un formato que Claude Code también lee.
- **No hace falta un único harness.** Stripe usa minions para trabajo unattended y Cursor o Claude Code para trabajo attended. Lo que se estandariza es el contexto y el entorno, no el programa.
- **Propuesta**: un harness recomendado (golden path) para devs, uno fijo para los agentes de background, y todo el contexto en formatos portables.

### Harness = motor + capa de forma de trabajo
- **Motor**: el programa que corre el loop (Claude Code, Agent SDK). Es intercambiable.
- **Capa de forma de trabajo**: el workflow (ticket → spec/SDD → plan → código → tests → verify → PR), las skills, los comandos, los hooks, las reglas y los MCPs. Esto es lo que se estandariza.
- Se arma **por capas que se componen**, no con harnesses separados:
  1. **Base de la organización**: workflow común, template de PR, convenciones, hooks de seguridad y MCPs comunes.
  2. **Por dominio**: frontend (componentes, checks visuales con browser, a11y), backend (contratos de API, migraciones, observabilidad), infra (terraform plan, policies).
  3. **Por repo**: AGENTS.md y el comando de verificación propio.
- Un dev o un agente carga la base más las capas que aplican. Una tarea full-stack carga ambas.
- **Lo obligatorio se fuerza con hooks o gates de CI, no solo con instrucciones.** Una skill es una sugerencia; un gate es una garantía.
- El proceso escala con el tamaño de la tarea: SDD completo para features, camino corto para bugfixes.
- Los agentes usan las mismas capas. Donde un dev confirmaría a mano, el agente pasa por un gate determinístico.

### Reglas de seguridad de la capa base del harness (para devs y agentes, en todos los repos)
Van en la capa base del harness (`CLAUDE.md`/`AGENTS.md`, hooks y CI), y se aplican igual en repos privados y públicos.
1. **Nunca escribir valores de secrets** en archivos, commits, PRs, issues, comentarios ni chats. Los archivos de configuración solo tienen referencias (variables de entorno), y los valores llegan por External Secrets.
2. **`.gitignore` desde el primer commit** para `.env*`, kubeconfigs, claves, archivos de estado (por ejemplo, `*.tfstate`) y credenciales locales.
3. **Detección automática de secrets en dos capas**: un hook de pre-commit con gitleaks (gratis, local) y un job de CI que corre gitleaks en cada PR. En repos privados, el push protection de GitHub requiere un plan pago; gitleaks cubre ese hueco.
4. **Nunca imprimir secrets en el CI** (nada de `echo` de variables sensibles; GitHub enmascara los secrets conocidos, pero no los derivados).
5. **Imágenes sin secrets adentro**: se inyectan en runtime, nunca en el build.
6. **CI en runners de GitHub**, no self-hosted, mientras exista la posibilidad de que el repo sea público. Los PRs de forks no reciben secrets, y `pull_request_target` está prohibido salvo revisión explícita.
7. **Ningún cambio al clúster por fuera de Git** (todo pasa por Argo CD).
8. **Si un secret se filtra: rotarlo de inmediato.** Borrarlo del historial no alcanza.

## Principio: MCP de la plataforma (la IDP expuesta como tools)
- **Un mismo MCP** para devs locales y agentes remotos. Expone la plataforma interna: catálogo de servicios, templates, recursos, deploys y releases.
- **Lectura**: buscar un servicio y obtener su repo, owner, stack, dependencias, docs y runbooks; ver entornos, estado de deploys y releases.
- **Acción**: crear un servicio desde un template, crear un release, deployar a staging. Producción queda detrás de una aprobación humana.
- **Tools de intención, no de infraestructura cruda**: `deploy_service(name, env)`, no YAML de K8s.
- **La fuente de verdad es el catálogo** (tipo Backstage `catalog-info.yaml`). Si el catálogo está mal, el MCP responde mal.
- **Identidad**: un dev local actúa con su propio usuario (OAuth). Un agente remoto actúa en nombre de quien lo pidió, con scopes reducidos. Todo queda en un audit log.
- **Pocas tools por defecto**: subconjuntos por tipo de agente, y las acciones mutables con dry-run y de forma idempotente.

### Tools del MCP — v1 (decidido)
Casi todas de lectura. Las acciones riesgosas quedan para cuando la autenticación esté resuelta.
- **Lectura**
  - `find_service`: buscar un servicio en el catálogo de Backstage y obtener su repo, owner y stack.
  - `get_service_docs`: docs (TechDocs) y dependencias de un servicio.
  - `get_deploy_status`: estado de los deploys del servicio por entorno (Argo CD).
- **Acción**
  - `list_templates`: listar los templates disponibles.
  - `create_service`: crear un servicio nuevo desde un template (scaffolder), con dry-run primero.
- **v2 (después de auth)**: deploys y releases (staging primero; producción con aprobación humana).

### Hosting y MCPs por servicio
- **El MCP de la plataforma es un plugin del backend de Backstage** (`@backstage/plugin-mcp-actions-backend`), así que corre dentro de Backstage, en el clúster, y se expone por Traefik con el transporte HTTP de MCP. Ver "Dónde viven los MCPs" en la conclusión.
- **Cualquier servicio puede tener su propio MCP**, y se trata como un servicio de primera clase:
  1. **Template en Backstage** para crear un MCP server, con auth y telemetría (OTel) ya incluidas.
  2. **Registro en el catálogo** como una API de tipo MCP, con su owner.
  3. **MCP gateway delante de todos**: descubre los MCPs desde el catálogo, autentica a quien llama y decide qué tools ve cada agente (allowlists). Es el patrón de Toolshed en Stripe.
- Resultado: devs y agentes tienen una sola puerta de entrada (el gateway), aunque atrás haya muchos MCPs.

### Para qué sirve el MCP gateway
Es a las tools lo que LiteLLM es a los modelos: una sola puerta controlada.
- **Una sola URL** para devs y agentes, aunque atrás haya muchos MCPs (plataforma, GitHub, Argo CD, Grafana, los de cada servicio).
- **Autenticación una sola vez** con Keycloak, en vez de configurarla en cada MCP.
- **Allowlists por agente**: cada agente ve solo las tools que declara su definición.
- **Credenciales fuera del agente**: el gateway guarda los tokens de los MCPs de atrás, y el agente nunca los ve.
- **Audit log** de cada llamada a una tool (quién, qué tool, con qué parámetros), más rate limits y métricas.
- **Propuesta**: con un solo MCP no hace falta desde el día uno. En el MVP, el agente se conecta directo al MCP de la plataforma. El gateway entra cuando haya más de un MCP o cuando se necesiten allowlists por agente; antes de construirlo, evaluar opciones existentes (incluida la función de gateway MCP de LiteLLM, para no sumar otro componente).

## Runtime de agentes (qué es y cómo fluye)
El **sandbox** es el pod aislado donde trabaja el agente. El **runtime** es el servicio que lo rodea: recibe el pedido, decide cuándo levantar el sandbox, lo sigue y lo limpia. El harness define *cómo* trabaja el agente; el runtime define *dónde y cómo* se ejecuta.

Flujo de un run:
1. **Recibir el pedido**: un mensaje en Slack (o desde web, CI o un ticket) llega al bot.
2. **Resolver**: el orquestador consulta el MCP de la plataforma para saber qué servicio y qué repo son, quién lo pidió y qué permisos y scopes corresponden.
3. **Encolar**: el run queda registrado (id, solicitante, agente, repo) y entra a la cola o workflow.
4. **Levantar el sandbox**: un pod efímero en K8s, idealmente tomado de un pool precalentado, con la imagen del entorno, el repo clonado, el harness instalado y un token de corta vida.
5. **Ejecutar**: el agente trabaja con el harness, usa los MCPs (plataforma, knowledge) a través del gateway y verifica localmente (lint y tests).
6. **Abrir el PR** y **seguir el resultado**: espera el CI; si falla, reintenta con tope (por ejemplo, 2 vueltas) y después escala a un humano.
7. **Avisar** en Slack con el link al PR y el estado.
8. **Limpiar**: destruir el pod y revocar el token. Los logs, trazas y costo del run quedan registrados.

## Identidad y permisos de servicios (decidido)
Regla de fondo: cero credenciales fijas, todo con credenciales de corta vida que rotan solas, y mínimo privilegio. Detalle y fuentes en `identidad-servicios.md`.
- **¿Quién soy?**: un **service account de K8s por servicio**. Kubernetes le da al pod un token firmado de corta vida.
- **¿A qué accedo en la nube?**
  - Local (RKE2): **OpenBao confía en el service account** (Kubernetes auth) y le entrega solo los secrets de ese servicio.
  - AWS (EKS): **EKS Pod Identity**, un rol IAM por servicio con mínimo privilegio y credenciales temporales automáticas. IRSA es la alternativa anterior.
- **¿A quién puedo llamar?**: **tokens de Keycloak entre servicios** (client credentials). Cada servicio pide un token con sus permisos y el que recibe lo valida.
- **Red**: **network policies que bloquean todo por defecto**; se abre solo lo necesario.
- **Service mesh: planificado, no ahora.** Al principio habrá unos 3–5 servicios productivos más los de la plataforma. Se suma (Linkerd, más simple, o Istio, más completo) cuando aparezca alguna de estas señales:
  - más de 15–20 servicios que se llaman entre sí;
  - un requisito de cifrar todo el tráfico interno (auditoría o compliance);
  - problemas para entender fallas entre servicios (timeouts, reintentos en cadena).
  - Qué agrega: mTLS automático, identidad verificada por llamada, políticas centrales, reintentos y timeouts, métricas de cada llamada. No reemplaza a los tokens: el mesh da la identidad del servicio y los tokens, los permisos de aplicación.
- **SPIFFE/SPIRE** (lo que usa Uber): solo si algún día hay multi-cloud o cargas fuera de K8s. Hoy sería sobreingeniería.

## Aislamiento de los agentes (decidido)
Los agentes ejecutan código que ellos mismos generan y dependencias bajadas de internet, que podrían ser maliciosas o tener errores graves.
- **Qué hace la industria**: las fintech van a VM o microVM. Stripe usa una VM EC2 por agente, en QA, sin producción y con el egress restringido. Ramp usa sandboxes de Modal (con gVisor). El coding agent de GitHub corre en runners efímeros de Actions. E2B usa microVMs Firecracker. Spotify usa pods de K8s (migraciones, menor riesgo). En común: sin acceso a producción, egress controlado y entornos descartables.
- **Pod endurecido (siempre)**: sin root ni privilegios, sin escalar privilegios, filesystem de solo lectura salvo la carpeta de trabajo, y límites de CPU y memoria (security context).
- **Red cerrada por defecto (siempre)**: base común para todo pod de agente: LiteLLM, el MCP gateway, GitHub y los registries de paquetes. Lo demás se abre solo si el agente lo declara.
  - LiteLLM controla las llamadas a modelos. Las network policies son las paredes que obligan a pasar por esa puerta (el agente no puede llamar directo a la API de un proveedor).
  - Las network policies de K8s trabajan con IPs, no dominios. Para permitir "solo github.com" se usan las políticas FQDN de **Cilium**, que ya es el CNI elegido.
- **Token de GitHub de corta vida por run.**
- **gVisor**: kernel en espacio de usuario entre el contenedor y el nodo, para que un código malicioso no escape por una falla del kernel. Se instala en los nodos y se activa con un RuntimeClass.
  - **Es un flag por agente en su definición. Arranca apagado por defecto, y más adelante pasa a estar prendido por defecto.**
  - Costo: algo más lento en disco y red, y algunas herramientas no son compatibles. Si un agente falla con gVisor, puede ir a una VM aparte.
- **Futuro (EKS)**: Kata Containers con Firecracker si se corre código de terceros o datos sensibles.
- **Los permisos salen de la definición del agente**: en el formulario de Backstage se eligen los MCPs, los servicios a los que llega y el budget. La plataforma lo traduce en tres cosas, que quedan en Git y las aplica Argo CD:
  1. la network policy del pod;
  2. la allowlist del MCP gateway;
  3. la key de LiteLLM con su budget.
  - Si se le saca un MCP a un agente, se ajusta todo solo, incluida la red.
  - **La base de seguridad no es configurable** (pod endurecido y bloqueo por defecto): la pone la plataforma siempre.

## Definiciones de agentes (decidido)
- **Patrón de la industria**: el registro es central y el ownership es de cada equipo (como Backstage con los servicios). Duolingo tiene un registry central donde los equipos crean agentes en unos 10 minutos, cada uno con su owner. Stripe pone el motor y los blueprints base, y cada equipo arma los suyos.
- **Decisión**: un **repo central de agentes**, una carpeta por equipo, cada agente con su owner en la definición. Si algún día hay varios equipos, se puede pasar a definiciones en el repo de cada equipo (registradas en el catálogo) sin cambiar el formato.
- **Crear un agente es un servicio más de la plataforma**: un template de Backstage con un formulario (prompt, modelo, harness, MCPs, servicios accesibles, budget, flag de gVisor). La plataforma abre un PR en el repo central y, al mergearse, Argo CD aplica todo. Es fácil de crear y queda versionado y revisado en Git.

## Dos formas de trabajar con agentes
1. **Agentes locales, attended**: el developer trabaja con Claude Code en su máquina y define subagentes en su configuración (un revisor, uno de tests). Él mira y guía. Es parte del harness.
   - **Subagentes personales**: quedan en la máquina de cada uno.
   - **Subagentes que sirven a todos** (por ejemplo, un revisor con los estándares de la empresa): van en el repo del harness y se distribuyen como plugin.
2. **Agentes de la plataforma, unattended**: corren solos en el clúster, se disparan desde Slack o el CI y viven en el repo central de agentes con su owner.
- Lo que une las dos formas: los mismos MCPs, el mismo gateway de modelos y el mismo contexto en cada repo.
- Un subagente local que funcione muy bien puede **"graduarse"** a agente de la plataforma, porque los dos se describen casi igual: prompt, modelo y tools.

## Warm pool (decidido)
Objetivo: que el agente arranque en segundos en vez de esperar a bajar la imagen, clonar el repo, instalar dependencias y calentar caches.
- **v1: imágenes con todo horneado.** La imagen (construida en el CI) trae el toolchain, las dependencias y los caches; el pod solo hace un `git pull`. No necesita nada extra en el clúster.
- **Más adelante, si el arranque empieza a molestar**:
  - **Volúmenes con el repo pre-clonado**: un job periódico (Ramp lo hace cada 30 min) clona, instala y saca un snapshot del disco, y el pod nuevo lo monta. Sirve para repos grandes.
  - **Pods pre-creados esperando**: siempre hay algunos listos sin tarea; un controller los repone. Es lo más rápido (Stripe apunta a menos de 10 s), pero lo más complejo y caro.

## Estado del agente y reanudación (pendiente de diseñar)
- **Temporal guarda en qué paso va el run, no lo que el agente "tiene en la cabeza".** Si el pod se cae, Temporal reintenta ese paso en un pod nuevo; lo ya hecho (pod creado, PR abierto) no se repite, pero el trabajo del agente dentro del paso arranca de cero.
- **MVP**: reintentar el paso desde cero.
- **A pensar**: guardar el estado del agente afuera del pod para retomar donde quedó. Opciones: commits parciales al branch, o guardar la sesión del harness en object storage (Claude Code puede retomar una sesión guardada).

## RAG de conocimiento (pospuesto, último en el plan)
- Hoy no lo necesitan ni la plataforma ni el agente de PRs: un agente de código busca en el repo (grep, archivos, `AGENTS.md`), y lo de afuera lo cubre el MCP de la plataforma con las TechDocs de Backstage.
- Lo necesitará un agente de soporte u on-call, o los devs para onboarding: conocimiento disperso en runbooks, postmortems, Jira, Slack y ADRs.
- **Orden**: primero se construye el agente que resuelve issues, que va generando documentación. Cuando haya suficiente documentación, entra el RAG como un servicio más de la plataforma, con su propio MCP. Sin documentación, un RAG no tiene qué buscar.

## Enfoque y MVP
- **Es como una "software factory" con agentes, pero con humano en el loop.** Lo que se construye es la plataforma sobre la que correría esa fábrica, siguiendo el patrón de las big tech: agentes encima de la misma plataforma que usan los developers. Hoy un template de Backstage crea un servicio desde un formulario; mañana lo dispara un agente desde un prompt, y otro agente revisa el PR. Encadenar agentes (spec → implementación → review) sobre esta base no obliga a rehacer nada.
- **Cuidado principal**: no construir toda la plataforma antes de tener el primer agente funcionando (riesgo de meses armando Keycloak, Temporal, Langfuse, etc. sin ver un PR hecho por un agente).
- **MVP = un camino corto de punta a punta**: el clúster, Argo CD, Backstage con un template, y un agente que desde Slack abra un PR. Lo demás se suma cuando haga falta.

## Arquitectura de un agente (conceptos)
| Concepto | Qué es | En nuestra plataforma |
|---|---|---|
| Reasoning | El modelo decide el próximo paso | El modelo, vía LiteLLM |
| Action | Ejecuta el paso con una tool | Tools y MCPs (vía el MCP gateway) |
| State | Lo que el agente sabe hasta el momento | Dentro del run: el harness. Fuera (en qué paso va el run): Temporal |
| Agent loop | Piensa → actúa → observa → actualiza → repite | El harness (Claude Code) |

## Conclusión: repos, MCPs y plan por fases (decidido)

### Nombre
- Plataforma: **Kruzer**.
- **Repos privados en la cuenta personal de GitHub.** Se pueden hacer públicos más adelante como muestra de código, o transferir a una organización `kruzer` si se vuelve comercial (GitHub redirige las URLs viejas). Para que la mudanza sea barata, el owner del repo y el registry de imágenes se definen en un solo lugar (variables del Makefile y values), nunca hardcodeados.
- Repo privado implica que Argo CD necesita credenciales para leerlo: una deploy key de solo lectura (o, más adelante, una GitHub App).
- **Las reglas de seguridad aplican igual aunque el repo sea privado** (ver "Reglas de seguridad de la capa base del harness"). Si algún día se hace público, todo el historial queda visible, así que tiene que estar limpio desde el primer commit. Antes de publicar, escanear el historial completo (por ejemplo, con gitleaks).
- Licencia: por decidir si se publica. Sin licencia (todos los derechos reservados) mantiene abierta la puerta comercial; una licencia open source (MIT/Apache) no se puede revocar para lo ya publicado.
- **Prefijo `kruzer-` solo para los componentes de la plataforma** (`kruzer-platform`, `kruzer-portal`, `kruzer-agent-runtime`, etc.). Los servicios que se construyen en Kruzer llevan su propio nombre.
- **Nombres de los agentes en Slack: pendiente.** Probablemente cada agente tenga su propio nombre (por ejemplo, un developer, un tester o un reviewer), en vez de un único bot.

### Estrategia de repos
- **Un repo por servicio** (no monorepo): encaja con el scaffolder de Backstage (un repo por template, con su `catalog-info.yaml`, CI y app de Argo), cada run de agente clona un repo chico (arranque rápido, permisos acotados) y un error de un agente rompe un servicio, no todo. Contra: los cambios que cruzan servicios requieren PRs coordinados; se mitiga con librerías compartidas versionadas y templates consistentes.
- Criterio para separar repos dentro de la plataforma: distinto ciclo de vida, distinto owner o distinto deploy. No partir de más al principio.

### Dónde viven los MCPs
- **Servicios propios: MCP embebido** en el servicio (endpoint `/mcp` junto a su API REST/gRPC, mismo proceso, repo y deploy). El template de servicio lo trae como opción.
- **Sistemas de terceros** (GitHub, Argo CD, Grafana): su MCP server oficial o de la comunidad, deployado como servicio aparte. Es configuración en `kruzer-platform`, sin repo propio.
- **MCP de la plataforma = plugin de Backstage**: Backstage trae `@backstage/plugin-mcp-actions-backend` (desde la v1.40), que expone las acciones del Actions Registry como tools MCP en `/api/mcp-actions/v1`. Las tools de la v1 (`find_service`, `get_service_docs`, `get_deploy_status`, `list_templates`, `create_service`) se escriben como acciones de un plugin propio en `kruzer-portal`. No hace falta un servicio ni un repo aparte.

### Qué es cada cosa en la capa de agentes
| Qué | Dónde vive | Se deploya |
|---|---|---|
| Motor + puerta de Slack (enruta cada pedido al agente correcto; los nombres de los agentes en Slack están pendientes), runner u orquestador, adaptadores de harness, API para CI/webhooks | `kruzer-agent-runtime` | Una vez, sirve a todos los agentes |
| Agentes de tarea (crear PR, review): definiciones (prompt, modelo, harness, MCPs, permisos, triggers, flags) | `kruzer-agents` | No: los ejecuta el runtime en pods efímeros |
| Agentes con lógica propia y siempre corriendo (por ejemplo, un bot de soporte conversacional) | Su propio repo, desde un template "agent service" | Sí, como cualquier servicio, usando LiteLLM, el MCP gateway, Langfuse y Keycloak |

### Componentes y repos
| Componente | Repo | Cuándo se crea |
|---|---|---|
| Infra base y GitOps (Makefile del clúster, apps de Argo, config de todos los componentes y de los MCPs de terceros) | `kruzer-platform` | Fase 0 |
| Portal: Backstage, templates y plugin MCP de la plataforma | `kruzer-portal` | Fase 1 |
| Runtime de agentes | `kruzer-agent-runtime` | Fase 2 |
| Definiciones de agentes | `kruzer-agents` | Cuando haya más de un agente (fase 3); antes pueden vivir en el runtime |
| Harness (forma de trabajo: plugins, skills, hooks y reglas) | `kruzer-harness` | Cuando se estandarice la forma de trabajo (fase 3 o 4) |
| Imagen del entorno (compartida por devs y sandboxes) | Dentro de `kruzer-agent-runtime` al principio | Fase 2 |
| Gateways (LiteLLM, MCP gateway) | Configuración en `kruzer-platform` (LiteLLM y gateway MCP son productos existentes) | Fase 2 (LiteLLM); MCP gateway cuando haya más de un MCP |
| Knowledge (RAG) | `kruzer-knowledge` | Al final (fase 5) |

Dependencias: el runtime consume el harness, la imagen, los gateways y los MCPs. Los devs locales consumen el harness, la imagen y los mismos MCPs.

### Plan por fases
| Fase | Qué se construye | Resultado verificable |
|---|---|---|
| **0. Base** | RKE2 + Traefik, Argo CD con `kruzer-platform`, External Secrets + OpenBao, Prometheus + Grafana | `make up` levanta el clúster y Argo sincroniza todo desde Git |
| **1. Plataforma mínima** | Backstage con login de GitHub; un template agent-ready en Go (`AGENTS.md`, tests, verify, CI a GHCR y GitOps, `/mcp` opcional); plugin MCP de la plataforma v1 | Desde Backstage se crea un servicio y queda deployado por Argo |
| **2. Primer agente (MVP)** | LiteLLM; un agente en Slack; runner simple que lanza un Job de K8s con Claude Code headless (pod endurecido, imagen horneada, red cerrada) | Un mensaje en Slack termina en un PR abierto |
| **3. Review y calidad** | Agente de review (solo comenta); Temporal; Langfuse; Tempo y Loki; `kruzer-agents` | Cada PR recibe review de agente; se ve el trace y el costo de cada run |
| **4. Endurecer** | Keycloak SSO con roles; Kyverno; flag de gVisor; network policies por agente; RabbitMQ; entornos de preview; `kruzer-harness` | Políticas aplicadas, previews por PR, login único |
| **5. Software factory** | Backlog y agente de spec; cadena de agentes con aprobaciones; clasificador de riesgo en modo sombra; flag de aprobación; RAG | Un issue termina en un servicio con mínima intervención |

**Ajustes respecto de las decisiones anteriores, para que el MVP sea un camino corto:**
- **Keycloak pasa a la fase 4.** Al principio el único usuario es Juank, y Backstage usa el login de GitHub directo. Como todo va por OIDC, sumarlo después no rompe nada.
- **Temporal pasa a la fase 3.** Para el primer agente alcanza con un runner que crea un Job y espera. Temporal entra con los flujos largos (esperar CI, reintentar, encadenar agentes).

### Metodología de ejecución: SDD liviano por fase
- Este documento es la **arquitectura y el registro de decisiones**: se copia a cada repo como `docs/architecture.md` y se referencia desde el `CLAUDE.md`/`AGENTS.md`. No se le da a Claude Code como instrucción.
- Cada fase se ejecuta con tres archivos en su repo:
  1. `spec.md` (qué y por qué, fuera de alcance y criterios de aceptación): se escribe en el chat de planificación.
  2. `plan.md` (cómo): lo genera Claude Code desde el spec, y Juank lo aprueba.
  3. `tasks.md`: tareas chicas y verificables que Claude Code ejecuta una por una.
- Opcional: GitHub Spec Kit formaliza este flujo; para empezar alcanzan los tres archivos y el plan mode de Claude Code.

### Gaps hacia la software factory (a cubrir en las fases 3 a 5)
**Críticos**
1. **Entrada y especificación del trabajo**: backlog (GitHub Issues/Projects) y un agente de spec que convierta un pedido en spec y tareas, con aprobación antes de construir.
2. **Encadenamiento de agentes**: workflow de Temporal que compone spec → implementación → review → corrección → merge, con aprobaciones humanas (botón en Slack → señal a Temporal) y un tope de vueltas de review.
3. **Agente de code review**: trigger por webhook (GitHub App), comentarios inline con severidad y sin ruido, modelo o prompt distinto al del autor, y métrica de "% de comentarios útiles".
4. **Templates agent-ready**: `AGENTS.md`, tests, lint, comando de verificación único, CI completo, `catalog-info.yaml`, dashboards y alertas base.
5. **CI y entornos**: pipeline estándar (GitHub Actions), promoción dev → staging → prod y **entornos de preview por PR**.
6. **Servicios de datos de la plataforma**: Postgres con operador (CloudNativePG), cache (Redis/Valkey) y **object storage en local** (lo necesitan Loki, Langfuse y las conversaciones de los agentes; no está decidido), pedibles desde templates.

**Importantes**
7. **Políticas que se hagan cumplir** (Kyverno): rechazar pods no endurecidos o imágenes no firmadas.
8. **Cadena de suministro**: escaneo de imágenes y dependencias (Trivy), SBOM, firma (cosign) y escaneo de secrets en cada PR de agente.
9. **Prompt injection**: definir fuentes confiables y acciones que el contenido leído nunca puede disparar; protecciones de rama y `CODEOWNERS`.
10. **Capacidad del entorno local**: estimar recursos (Keycloak, Backstage, Temporal, Langfuse con ClickHouse, Loki, Prometheus, RabbitMQ, OpenBao, Postgres y pods de agentes); definir qué corre en local, un perfil liviano para el MVP y cuándo pasar a la nube.
11. **Evals como gate del repo de agentes**: un set de tareas de referencia en el CI de `kruzer-agents`.

**Menores**
12. DNS y TLS (cert-manager y dominio).
13. Backups de los Postgres (Velero o backups del operador).
14. Costos: límite de runs concurrentes y de pods, además de los budgets de LiteLLM.
15. Aprendizaje de los agentes: que actualicen `AGENTS.md` o las docs con lo que aprenden (alimenta el RAG).

## Pendientes
Los temas de planificación están cerrados y la conclusión está escrita. Queda:
1. **`spec.md` de la fase 0** para llevar a Claude Code en `kruzer-platform`.
2. **Estado del agente y reanudación**: diseñar cómo retomar el trabajo si se cae el pod (ver sección; para el MVP se reintenta desde cero).
3. **Más adelante, según las señales de cada sección**: service mesh, gVisor prendido por defecto, warm pool avanzado y RAG.

## Fuentes
- Stripe Minions: https://stripe.dev/blog/minions-stripes-one-shot-end-to-end-coding-agents-part-2
- Spotify Honk: https://engineering.atspotify.com/2025/11/spotifys-background-coding-agent-part-1
- Ramp Inspect: https://modal.com/blog/how-ramp-built-a-full-context-background-coding-agent-on-modal
- Duolingo agent platform: https://blog.duolingo.com/production-ready-ai-agent-platform/
- Uber uReview: https://www.uber.com/blog/ureview/
- Coinbase / Shopify / Ramp: https://thenewstack.io/enterprise-ai-agent-harness/
- OpenAI, Harness engineering: https://openai.com/index/harness-engineering/
- Vercel, 58% de PRs sin review humano: https://vercel.com/blog/58-percent-of-prs-in-our-largest-monorepo-merge-without-human-review
- Backstage MCP Actions Backend: https://backstage.io/docs/ai/mcp-actions
