# Fase 0 — Base de la plataforma

## Objetivo

Tener un clúster de Kubernetes local, reproducible con un comando, donde **Argo CD deploya todos los componentes base desde este repo**. Es la base sobre la que se construyen las fases siguientes (portal, agentes, etc.).

## Por qué

- Todo lo que viene después (Backstage, LiteLLM, el runtime de agentes) se deploya por GitOps. Sin esta base, no hay plataforma.
- Tiene que ser reproducible: destruir y recrear el entorno tiene que ser rutina, no un riesgo.

## Alcance

1. **Clúster local**
   - Una VM local creada desde el Makefile, con **RKE2** de un solo nodo.
   - **Traefik** como ingress. Verificar si la versión de RKE2 elegida lo trae incluido; si no, instalarlo en el bootstrap.
   - El kubeconfig se guarda fuera del repo (`~/.kruzer/`).
2. **Bootstrap de GitOps**
   - El Makefile instala **Argo CD** (Helm, versión fijada) y crea una app raíz (patrón app-of-apps) que apunta a este repo.
   - El repo es **privado**: Argo CD lo lee con una **deploy key de solo lectura**. La clave privada se genera fuera del repo y se carga en el clúster durante el bootstrap; nunca se commitea.
   - Después del bootstrap, Argo CD se gestiona a sí mismo desde el repo.
3. **Secrets**
   - **OpenBao** deployado por Argo CD, persistente (no en modo dev).
   - Inicialización y unseal documentados y automatizados con un script. Las unseal keys y el root token quedan **fuera del repo** (`~/.kruzer/`).
   - **External Secrets Operator** deployado por Argo CD, con un `ClusterSecretStore` hacia OpenBao usando Kubernetes auth.
   - Un **ejemplo funcional**: un `ExternalSecret` que lee un valor de OpenBao y lo materializa como `Secret` de Kubernetes.
4. **Observabilidad base**
   - **kube-prometheus-stack** (Prometheus + Grafana + Alertmanager) deployado por Argo CD.
   - Grafana accesible por el ingress, con los dashboards del clúster que trae el chart.
   - La contraseña de admin de Grafana llega por External Secrets, no hardcodeada.
5. **Acceso**
   - Argo CD, Grafana y OpenBao accesibles desde el navegador por Traefik, con hostnames bajo el dominio configurado.
6. **Higiene del repo**
   - `.gitignore`, hook de pre-commit con gitleaks y workflow de GitHub Actions que corre gitleaks y el lint en cada PR.
   - `README.md` con: requisitos, `make up`, `make down`, cómo hacer el unseal, URLs y troubleshooting básico.
   - Toda la configuración variable (owner del repo, dominio, recursos de la VM, versiones) en un solo lugar.

## Fuera de alcance

- Backstage, Keycloak, LiteLLM, Temporal, Langfuse, RabbitMQ, Loki y Tempo (fases siguientes).
- TLS con certificados reales (cert-manager): en local alcanza con HTTP o con certificados autofirmados de Traefik.
- Clúster multi-nodo, EKS y Terraform para la nube.
- Backups.

## Supuestos (confirmar o cambiar antes de aprobar el plan)

| Supuesto | Valor propuesto |
|---|---|
| Dónde corre la VM | Local, con **Multipass** (Mac con Apple Silicon, Ubuntu 24.04 arm64), provisionada con cloud-init |
| Recursos de la VM | **4 vCPU, 16 GB de RAM, 80 GB de disco** (configurable). Con 8 GB probablemente alcance para esta fase, pero no para las siguientes |
| RKE2 | Versión fijada que **trae Traefik incluido** (validado en el proyecto de referencia con v1.36.6) |
| Dominio local | **nip.io** (`<servicio>.<IP-de-la-VM>.nip.io`), sin editar `/etc/hosts`. Incluir el workaround del resolver de macOS si hace falta |
| Repo | `kruzer-platform`, privado, cuenta personal de GitHub |

## Proyecto de referencia: `rke2-gitops-observability`

Existe un proyecto previo (repo `devjuank/rke2-gitops-observability`, disponible en local) que ya resuelve parte de esta fase: VM con Multipass y cloud-init, RKE2 con Traefik, kube-prometheus-stack, Argo CD, hostnames con nip.io, un Makefile y un script de verificación.

**Usalo como punto de partida, no como destino:**
- **Reutilizá lo que ya funciona**: la creación de la VM (`infra/cloud-init.yaml`), los targets del `Makefile` (`up`, `down`, `urls`), el enfoque de `scripts/verify.sh` y las decisiones de `docs/DECISIONS.md`.
- **Lo que cambia en Kruzer**:
  - en la referencia, el Makefile instala el monitoreo y Argo CD solo sincroniza la app; en Kruzer, **Argo CD gestiona todo** (app-of-apps, incluido él mismo), y el Makefile solo hace el bootstrap;
  - en la referencia, los secrets los crea el Makefile; en Kruzer pasan por **OpenBao + External Secrets**;
  - la referencia no tiene repo privado con deploy key.
- **Leé solo lo relevante**: `Makefile`, `infra/`, `scripts/`, `deploy/monitoring/`, `deploy/argocd/` y `docs/`. Ignorá `app/` (el servicio Go) y los workflows de release: no aplican a esta fase.

## Criterios de aceptación

1. Desde una máquina limpia (con los requisitos del README instalados), **`make up` deja todo funcionando** sin pasos manuales, salvo el unseal de OpenBao si el diseño lo requiere y está documentado.
2. **`make down` destruye el entorno** por completo, y un nuevo `make up` lo recrea.
3. **`make up` es idempotente**: correrlo dos veces seguidas no falla ni duplica recursos.
4. En la UI de Argo CD, **todas las apps están `Synced` y `Healthy`**.
5. **Argo CD se gestiona a sí mismo**: un cambio en su configuración en el repo se aplica solo, sin correr comandos.
6. **Un cambio en Git se refleja en el clúster** sin intervención (por ejemplo, cambiar un valor de Grafana y ver que se aplica).
7. **El ejemplo de External Secrets funciona**: un valor escrito en OpenBao aparece en un `Secret` de Kubernetes, y si cambia en OpenBao, se actualiza.
8. **Grafana** es accesible por el ingress, con login (contraseña vía External Secrets) y dashboards del clúster con datos.
9. **gitleaks no encuentra nada** en todo el historial del repo, y el workflow de CI pasa en verde.
10. **Ningún valor sensible está en el repo**: kubeconfig, deploy key, unseal keys, root token y contraseñas viven fuera del repo o en OpenBao.
11. **Todas las versiones están fijadas.**
12. El README permite que otra persona (o un agente) levante el entorno sin ayuda.

## Preguntas para resolver en el plan

- Cómo instalar RKE2 en la VM (cloud-init de Multipass o script por SSH) y si trae Traefik.
- Cómo hacer el unseal de OpenBao de forma práctica en local (script que lee las keys desde `~/.kruzer/`) y qué pasa al reiniciar la VM.
- Estructura de carpetas del repo (por ejemplo, `bootstrap/`, `apps/`, `platform/<componente>/`, `clusters/local/`).
- Orden de sincronización entre apps (sync waves): por ejemplo, OpenBao antes de External Secrets, y External Secrets antes de Grafana.
