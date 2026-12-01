# Troubleshooting

Primer paso siempre: `make verify`. Cada ✘ indica qué componente revisar.

## Los nombres `*.nip.io` no resuelven

Algunos routers bloquean respuestas DNS que apuntan a IPs privadas (protección contra DNS rebinding). `make dns-check` lo detecta. Arreglo de una vez en macOS (solo afecta a `*.nip.io`):

```sh
sudo mkdir -p /etc/resolver && echo 'nameserver 1.1.1.1' | sudo tee /etc/resolver/nip.io
```

## Una app queda `Progressing` o `Degraded`

- **`openbao` `Progressing`:** está sellado → `make unseal`. Ver [Operación](operations.md#openbao-unseal-y-reinicios).
- **`secrets-demo` o `monitoring` `Degraded` después de un reinicio:** External Secrets todavía no resincronizó. Si OpenBao estaba sellado, `make unseal` lo abre y fuerza el resync. Si ya estaba abierto, External Secrets reintenta solo (puede tardar unos minutos).
- **Otros casos:** `kubectl -n argocd get applications` y la UI de Argo CD muestran el recurso y el error.

## Cambié algo en Git y no se aplica

Argo CD consulta Git cada 2-3 minutos. Si la app raíz no avanza de commit, revisar que el push llegó a `main` y que `make verify` muestre "Argo CD reads the repo".

## Argo CD se rompió por un values inválido

Si Argo CD no puede sincronizarse a sí mismo:

1. Corregir el values, commit y push.
2. `FORCE=1 make platform-up` lo reinstala desde el repo.

`make lint` renderiza los values antes del commit para evitarlo.

## Cambió la IP de la VM

`make up` actualiza el contrato y todos los hostnames. Si `kubectl` falla por el certificado de la API (que se generó con la IP anterior): `make down && make up`.

## Falta memoria

La VM usa 10 GB ([`clusters/local/infra.yaml`](../clusters/local/infra.yaml)). Se puede probar con menos al crearla (`make up VM_MEMORY=8G`), pero las fases siguientes van a necesitar más. No conviene tener otras VMs grandes prendidas al mismo tiempo (`multipass list`).

## La deploy key

- Si `make up` dice que la key tiene permisos de escritura: borrarla en GitHub (Settings → Deploy keys) y volver a correr.
- Sin `gh` autenticado, `make up` imprime la clave **pública** para registrarla a mano.

## La VM no arranca o RKE2 no responde

```sh
multipass list
multipass exec kruzer -- sudo journalctl -u rke2-server --no-pager | tail -50
```

Como último recurso: `make down && make up`. El estado de la plataforma está en Git y se recrea solo. Los datos de OpenBao (secrets cargados a mano) se pierden.
