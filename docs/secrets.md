# Secrets

Los valores **nunca** pasan por Git ni por un chat. Los servicios solo leen `Secret` normales de Kubernetes; no hablan con el backend.

## Flujo

```
backend                     ClusterSecretStore        ExternalSecret            Secret
(OpenBao en local,    →     platform-secrets    →     (en Git, por servicio) →  (Kubernetes)
 AWS Secrets Manager                                   solo referencias
 en EKS)
```

- Hay un único `ClusterSecretStore`, llamado **`platform-secrets`**. Ningún `ExternalSecret` nombra el backend: para migrar a AWS Secrets Manager se cambia el store y no se toca ningún servicio.
- External Secrets entra a OpenBao con su propio service account (Kubernetes auth), sin credenciales fijas, y solo puede leer `platform/*` (policy en [`platform/openbao/policies/`](../platform/openbao/policies/)).

## Convención de rutas

| Para | Ruta en el backend |
|---|---|
| Componentes de la plataforma | `platform/<namespace>/<nombre>` |
| Servicios (fases siguientes) | `services/<servicio>/<nombre>` |

Se usan las mismas rutas en OpenBao y en AWS Secrets Manager.

## Usar un secret desde un componente

Se agrega un `ExternalSecret` en Git que referencia el store y la ruta. Ejemplo funcional: [`platform/secrets-demo/external-secret.yaml`](../platform/secrets-demo/external-secret.yaml).

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: example
  namespace: kruzer-demo
spec:
  refreshInterval: 1m
  secretStoreRef:
    kind: ClusterSecretStore
    name: platform-secrets
  target:
    name: example
  data:
    - secretKey: message
      remoteRef:
        key: platform/demo/example
        property: message
```

## Escribir un valor en OpenBao (local)

- **UI:** `http://bao.<IP>.nip.io/ui/`, con el root token que copia `make openbao-token`.
- **CLI:** dentro del pod, pasando el token y el valor por stdin, para que no queden en el historial ni en la lista de procesos. Primera línea, el token; después, el valor:

```sh
export KUBECONFIG=~/.kruzer/local/kubeconfig
{ jq -r .root_token ~/.kruzer/local/openbao-init.json; printf '%s' "<valor>"; } \
  | kubectl -n openbao exec -i openbao-0 -- sh -c \
    'read -r BAO_TOKEN; export BAO_TOKEN; bao kv put -mount=secret platform/<namespace>/<nombre> <clave>=-'
```

External Secrets lo lleva al `Secret` en el próximo refresh del `ExternalSecret`.

## Secrets que crea `make up`

Solo si todavía no existen; nunca pisa un valor:

| Ruta | Contenido |
|---|---|
| `platform/monitoring/grafana-admin` | Usuario y contraseña aleatoria del admin de Grafana |
| `platform/demo/example` | Valor de ejemplo no sensible (lo reescribe `make verify` para probar el flujo) |

Grafana solo lee la contraseña de admin en su primer arranque. Si se cambia en OpenBao, hay que reiniciar el pod de Grafana.

## Reglas

- Los agentes pueden pedir que un secret exista, pero nunca ver ni cargar su valor.
- Si un secret se filtra: rotarlo de inmediato. Borrarlo del historial no alcanza.

Reglas completas en [`CLAUDE.md`](../CLAUDE.md).
