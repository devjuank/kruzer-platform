# Operación

## Comandos

| Comando | Qué hace |
|---|---|
| `make up` | Crea o prende todo: `infra-up` + `platform-up`. Idempotente |
| `make down` | Destruye el entorno |
| `make verify` | Checks de aceptación contra el entorno que está corriendo |
| `make infra-up` / `make infra-down` | Solo la capa de infra (VM + clúster) |
| `make platform-up` | Solo la capa de plataforma (bootstrap de Argo CD, OpenBao, espera) |
| `make unseal` | Abre OpenBao después de un reinicio |
| `make urls` | URLs de las UIs |
| `make status` | Nodos y pods |
| `make dns-check` | Comprueba que `*.nip.io` resuelva en esta máquina |
| `make lint` / `make scan` | Validación estática / gitleaks (ver [Configuración](configuration.md#validar-antes-de-commitear)) |

Todos aceptan `ENV=<entorno>` (por defecto, `local`).

## URLs y credenciales

El dominio es `<IP-de-la-VM>.nip.io`, así que no hace falta editar `/etc/hosts`. `make urls` muestra las URLs reales.

| UI | URL | Usuario | Credencial |
|---|---|---|---|
| Argo CD | `http://argocd.<IP>.nip.io/` | `admin` | `make argocd-password` |
| Grafana | `http://grafana.<IP>.nip.io/` | `admin` | `make grafana-password` |
| Prometheus | `http://prometheus.<IP>.nip.io/` | — | — |
| Alertmanager | `http://alertmanager.<IP>.nip.io/` | — | — |
| OpenBao | `http://bao.<IP>.nip.io/ui/` | token | `make openbao-token` |

Los targets de credenciales **copian al portapapeles** y nunca imprimen el valor. Todo es HTTP: TLS está fuera del alcance de la fase 0.

## OpenBao: unseal y reinicios

OpenBao arranca **sellado** cada vez que su pod se reinicia (por ejemplo, al reiniciar la VM o la Mac). Mientras está sellado:

- los `Secret` de Kubernetes que ya existen siguen ahí, así que lo que está corriendo no se cae;
- no se pueden leer valores nuevos, y la app `openbao` aparece `Progressing`.

Para resolverlo: `make up` (lo detecta y hace el unseal) o solo `make unseal`. Después del unseal, el script le pide a External Secrets que resincronice todo de inmediato (si no, podría tardar hasta ~16 minutos en reintentar).

## Material sensible local

Vive en `~/.kruzer/`, **fuera del repo** y con permisos `600`. Nunca se imprime ni se commitea.

| Archivo | Qué es | Al hacer `make down` |
|---|---|---|
| `~/.kruzer/deploy-key` | Clave SSH de solo lectura con la que Argo CD lee el repo | Se conserva (sigue registrada en GitHub) |
| `~/.kruzer/local/kubeconfig` | Acceso admin al clúster | Se borra |
| `~/.kruzer/local/cluster.yaml` | Contrato infra → plataforma (no sensible) | Se borra |
| `~/.kruzer/local/openbao-init.json` | Unseal key y root token de OpenBao | Se borra (sin el clúster no sirven) |

Si se pierde `openbao-init.json` con el clúster vivo, los datos de OpenBao quedan inaccesibles: recrear con `make down && make up`.

## Verificación y CI

- `make verify`: unos 55 checks agrupados por componente, incluido el flujo de punta a punta de External Secrets (escribe un valor nuevo en la ruta de demo y compara hashes, nunca valores). El mapa de criterios de aceptación → checks está en la cabecera de [`scripts/verify.sh`](../scripts/verify.sh).
- CI ([`.github/workflows/ci.yml`](../.github/workflows/ci.yml)): gitleaks del historial completo y `make lint` en cada PR y push a `main`, en runners de GitHub, con herramientas fijadas por checksum.
