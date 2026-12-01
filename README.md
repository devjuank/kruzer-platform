# kruzer-platform

Definición declarativa de la plataforma **Kruzer** (AI software factory). Este repo crea el clúster, instala Argo CD y, desde ahí, **Argo CD deploya todo lo demás desde Git** (GitOps).

## Requisitos

Mac con Apple Silicon y 16 GB de RAM o más:

```sh
brew install --cask multipass
brew install kubectl helm yq jq gh gitleaks kubeconform shellcheck
gh auth login
```

Detalle en [Primeros pasos](docs/getting-started.md).

## Uso rápido

```sh
make hooks      # una vez por clon: gitleaks como hook de pre-commit
make up         # crea o prende todo (idempotente)
make verify     # checks de aceptación (✔/✘)
make urls       # URLs de las UIs
make down       # destruye el entorno
```

`make help` lista todos los comandos.

## Documentación

| Documento | Para qué |
|---|---|
| [Primeros pasos](docs/getting-started.md) | Requisitos, primer `make up` y cómo comprobar que todo funciona |
| [Operación](docs/operations.md) | Comandos, URLs y credenciales, unseal y reinicios, material sensible local |
| [Configuración](docs/configuration.md) | Cómo está armado (dos capas), dónde cambiar cada cosa, cómo sumar un entorno |
| [Secrets](docs/secrets.md) | Flujo OpenBao → External Secrets → Secret, convención de rutas |
| [Troubleshooting](docs/troubleshooting.md) | Problemas conocidos y su arreglo |
| [Arquitectura](docs/architecture.md) | Visión de Kruzer y registro de decisiones |
| [Fases](specs/) | `spec.md`, `plan.md` y `tasks.md` de cada fase |

## Reglas

Las reglas de trabajo y de seguridad están en [`CLAUDE.md`](CLAUDE.md) y aplican a personas y agentes. Lo esencial: todo cambio al clúster pasa por Git, y ningún valor de un secret se escribe en archivos, commits ni mensajes.
