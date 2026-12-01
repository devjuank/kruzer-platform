# kruzer-platform

Repo de la plataforma **Kruzer**, una AI software factory: personas y agentes de AI construyen, despliegan y operan software por el mismo camino. Las personas llevan el timón; los agentes ejecutan.

Este repo es la **definición declarativa de la plataforma desplegada**: crea el clúster, instala Argo CD y, a partir de ahí, Argo CD deploya todo lo demás desde este repo (GitOps).

- Arquitectura y decisiones: `docs/architecture.md`. Leelo antes de proponer cualquier diseño.
- Trabajo por fases: `specs/fase-N/spec.md` (qué y por qué), `plan.md` (cómo) y `tasks.md` (pasos).

## Cómo trabajamos (SDD liviano)

1. Para cada fase, leé `spec.md` y `docs/architecture.md`.
2. Proponé `plan.md` (diseño técnico, estructura de carpetas, versiones y decisiones con su justificación) y `tasks.md` (tareas chicas, cada una con su forma de verificarla). **No implementes nada hasta que el plan esté aprobado.**
3. Ejecutá una tarea por vez: implementar → verificar → commit. Marcá la tarea como hecha en `tasks.md`.
4. **Si aparece una decisión de arquitectura que no está en el spec ni en `docs/architecture.md`, frená y preguntá.** No la resuelvas por tu cuenta.
5. Si el spec y la realidad chocan (por ejemplo, una herramienta no funciona como se esperaba), documentalo en `plan.md` y preguntá antes de cambiar de enfoque.

## Principios técnicos

- **GitOps**: ningún cambio al clúster por fuera de Git. El Makefile solo crea el clúster y hace el bootstrap de Argo CD; todo lo demás es una app de Argo CD.
- **Declarativo e idempotente**: correr `make up` dos veces no rompe nada.
- **Versiones fijadas** (charts, imágenes, binarios). Nada de `latest`.
- **Configuración en un solo lugar**: owner del repo, dominio, registry y recursos de la VM viven en un archivo de configuración o en variables del Makefile, nunca repetidos ni hardcodeados.
- **Open source y self-hosted primero.**
- Idioma: código, nombres, commits y comentarios en inglés. Specs y docs de decisiones pueden estar en español.
- Commits con Conventional Commits (`feat:`, `fix:`, `chore:`, `docs:`).

## Reglas de seguridad (obligatorias, sin excepciones)

El repo es privado, pero se trabaja como si fuera público: el historial tiene que estar limpio desde el primer commit.

1. **Nunca escribir valores de secrets** en archivos, commits, PRs, issues ni mensajes. La configuración solo lleva referencias; los valores llegan por External Secrets desde OpenBao.
2. **`.gitignore` desde el primer commit**: `.env*`, kubeconfigs, claves (`*.pem`, `*.key`), `*.tfstate*` y cualquier archivo de credenciales locales.
3. **gitleaks** como hook de pre-commit y como job de CI en cada PR. Si gitleaks falla, no se commitea.
4. **Nunca imprimir secrets** en scripts ni en el CI.
5. **Imágenes sin secrets adentro**: se inyectan en runtime.
6. **CI en runners de GitHub** (no self-hosted). No usar `pull_request_target`.
7. Material sensible de bootstrap (unseal keys y root token de OpenBao, kubeconfig) se guarda **fuera del repo** (por ejemplo, en `~/.kruzer/`) y nunca se loguea.
8. Si un secret se filtra: avisar de inmediato para rotarlo. Borrarlo del historial no alcanza.

## Verificación

Antes de dar una tarea por terminada:
- `make lint` (o el equivalente que defina el plan): YAML válido, manifests y charts renderizan.
- gitleaks sin hallazgos.
- Si la tarea toca el clúster: las apps de Argo CD están `Synced` y `Healthy`.
