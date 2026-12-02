# Norte Motor: venta de autos y posventa

Demo funcional en espanol, con precios ilustrativos en CAD. Predeterminado actualizado a **West US 3**, `Standard_D4s_v4`, **sin seleccion ni distribucion zonal explicita**. Opciones verificadas en `infra\deployment-options.json`; guia basica en **[PASO-A-PASO.md](PASO-A-PASO.md)** y manual tecnico en **[DESPLIEGUE.md](DESPLIEGUE.md)**. Los intentos del usuario ya aprovisionaron parte del entorno; estado e incidencias en `VALIDACION.md`.

## Arquitectura

```mermaid
flowchart LR
    U[Navegador] -->|HTTP 80| G[Application Gateway WAF_v2<br/>Listener HTTP / Detection<br/>Sin seleccion zonal explicita]
    G -->|HTTP 80 privado| L[Standard Load Balancer interno<br/>10.70.17.10]
    L -->|HTTP 8080| A[AKS privado Linux<br/>Un pool regional / 1-2 nodos<br/>3 replicas Flask + Gunicorn]
    A -->|TDS 1433 / TLS 1.2+| S[SQL Managed Instance<br/>General Purpose / 4 vCores / 32 GB<br/>Endpoint VNet privado]
    R[ACR Premium / Private Link] -->|Imagenes HTTPS| A
    A -->|Workload Identity / HTTPS| E[Microsoft Entra]
    G -. Logs .-> M[Log Analytics]
    A -. Logs API y auditoria .-> M
    D[Runner conectado a VNet<br/>Azure CLI + Docker Linux + Python<br/>kubectl + kubelogin + ODBC 18] -->|HTTPS API privado| A
    D -->|Bootstrap Entra / TDS TLS| S
```

La aplicacion es un monolito modular stateless: evita microservicios, colas y caches innecesarios en desarrollo. Todas las replicas comparten SQL MI; no se ejecuta seed al arrancar cada replica.

| Componente | Configuracion |
|---|---|
| VNet | `10.70.0.0/16` |
| Nodos AKS | `10.70.0.0/20`; Azure CNI Overlay + Cilium; pods `10.244.0.0/16`; servicios `10.240.0.0/16` |
| Gateway | Subred dedicada `10.70.16.0/24`; IP Standard estatica sin zonas elegidas; HTTP:80 frontend y backend; autoscale 2-3 |
| Ingress privado | `10.70.17.0/24`; IP de servicio `10.70.17.10`; solo origen de gateway permitido |
| SQL MI | `10.70.18.0/24` dedicada/delegada, NSG y route table; conexion Proxy por 1433 |
| Private Endpoints/runner | `10.70.19.0/24`; DNS privado de ACR vinculado a VNet |
| AKS | Tier Standard, API privado sin FQDN publico, Entra/Azure RBAC, cuentas locales deshabilitadas |
| Nodos y replicas | Un pool System regional; 1-2 nodos `Standard_D4s_v4` (4 vCPU, 16 GiB), tres replicas y PDB 2; sin afinidad ni spread por zona |
| SQL desarrollo | `GP_Gen5`, 4 vCores, 32 GB, `LicenseIncluded`, backups LRS/7 dias, sin redundancia zonal, Entra-only |
| Observabilidad | Logs WAF/access y control plane AKS a Log Analytics; app a stdout; retencion 30 dias, tope diario 1 GB |

El API privado **no** significa cluster sin salida: nodos y workloads usan HTTPS para plataforma, registro e identidad. El balanceador Standard proporciona egress explicito. No hay IP publica en nodos ni endpoint publico de datos SQL/ACR. SQL MI ya tiene endpoint VNet privado y no necesita otro Private Endpoint. El trafico web si es HTTP como se acordo; la base de datos no habla HTTP.

El modo regional no garantiza tolerancia zonal, aunque se conserven tres replicas. La plataforma puede asignar nodos a cualquier zona o no publicar etiquetas zonales; no se fija una zona fisica. ACR tiene redundancia automatica en regiones compatibles y su flag heredado no permite desactivarla; se omite. Application Gateway y el control plane de AKS conservan la disponibilidad interna gestionada por Azure. SQL usa `zoneRedundant: false` y backups LRS: es una decision de desarrollo, no HA/DR completo. General Purpose admite stop/start explicito, no auto-pause; almacenamiento y otros servicios siguen facturando al detener compute.

## Funcionalidad y datos

- Catalogo de autos con marca, kilometraje y precio maximo; detalles de ano, combustible, ubicacion, garantia y VIN ficticio.
- Repuestos filtrables por vehiculo vendido (marca/modelo/ano); compatibilidad **ilustrativa**, no apta para reparaciones reales.
- Carrito mixto, precios calculados en servidor y pedidos persistentes con pago simulado. Descuento de stock atomico, rollback total ante faltantes e idempotencia por UUID.
- Garaje de autos vendidos; citas de 30 minutos, tres bahias, horario Toronto lunes-sabado 08:00-17:00, reserva hasta 90 dias y cancelacion con liberacion de cupo.
- Seed idempotente: 9 autos disponibles, 1 auto vendido y 8 repuestos. No vuelve a poner en venta autos comprados ni restaura stock consumido.

Todas las personas comparten `cliente-demo`: no hay autenticacion de clientes, tarjetas, datos personales, cobros, impuestos, matricula, envio, financiamiento, imagenes comerciales ni una integracion real con talleres. Es un prototipo de desarrollo, no una tienda de produccion. Las ilustraciones SVG son propias. El navegador no carga fuentes, scripts ni imagenes externos.

### Referencias funcionales consultadas

| Sitio | Patron usado |
|---|---|
| [CarMax](https://www.carmax.com/) | Inventario con precio, kilometraje y disponibilidad |
| [AutoNation](https://www.autonation.com/) y [citas de servicio](https://www.autonation.com/service/schedule-service.htm) | Integracion de autos, partes y servicio posventa |
| [AutoZone](https://www.autozone.com/parts/chevrolet) | Compatibilidad por ano/marca/modelo y compra de partes |

Se revisaron paginas oficiales indexadas. La descarga directa devolvio HTTP 403: no se probaron sus carritos, pagos ni procesos privados. Se tomaron patrones funcionales sin copiar marcas, textos, disenos ni fotos.

## Obtener el codigo

```powershell
Set-Location $HOME
git clone https://github.com/techavez_microsoft/autos-aks.git
Set-Location .\autos-aks
```

El repositorio incluye aplicacion, datos sinteticos de seed, pruebas, infraestructura y manuales. Los entornos Python, bases SQLite, credenciales, configuracion personal de herramientas y reportes generados en `.artifacts` se conservan solo localmente. Los scripts permiten regenerar los reportes; la evidencia resumida esta en `VALIDACION.md`. La disponibilidad y las cuotas historicas deben revalidarse para cada suscripcion.

## Probar localmente

PowerShell 7, Python 3.12+ y Azure CLI con Bicep. No hace falta Azure para probar la aplicacion con SQLite; SQLite es solo el adaptador local, no la base desplegada.

```powershell
Set-Location (Join-Path $HOME 'autos-aks')
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r .\app\requirements-dev.txt
.\.venv\Scripts\python.exe -m playwright install chromium
# Si az bicep version indica que falta el compilador:
az bicep install
.\scripts\validate-local.ps1 -Browser

Push-Location .\app
..\.venv\Scripts\python.exe seed.py
..\.venv\Scripts\python.exe server.py
# Abrir http://127.0.0.1:8080; Ctrl+C detiene el servidor.
Pop-Location
```

`validate-local.ps1` compila Bicep, analiza sintaxis PowerShell, ejecuta unittest/Chromium, valida objetos contra JSON Schemas Kubernetes 1.34 strict y ejecuta Checkov sobre ARM compilado. Los schemas publicos se descargan y cachean en `.artifacts`; no se envia codigo al servicio externo.

## Despliegue desde Visual Studio Code

Seguir **[DESPLIEGUE.md](DESPLIEGUE.md)**: herramientas, suscripcion/grupo Entra, registro de proveedores, preflight, RG, ARM validate/what-if, infraestructura, VPN/DNS, permisos, seed SQL y publicacion.

| Opcion consultada | Region | SKU | Zonas explicitas | Margen Compute / cuota MI libre |
|---|---|---|---|---|
| Predeterminada | West US 3 | `Standard_D4s_v4` | Ninguna | Requiere 12 de 100 vCPU; MI 960 vCores |
| Alternativa Intel con disco temporal | West US 3 | `Standard_D4ds_v4` | Ninguna | Requiere 12 de 100 vCPU; MI 960 vCores |
| Alternativa AMD | West US 3 | `Standard_D4as_v4` | Ninguna | Requiere 12 de 50 vCPU; MI 960 vCores |

Las tres opciones tienen 4 vCPU y 16 GiB. La generacion v4 se elige por disponibilidad real, no por una recomendacion de precio. El preflight revisa SKU, Gen2/x64, cifrado en host, cuota Compute, AKS GA y SQL MI standalone `GP_Gen5` 4/32 con licencia incluida. **`Visible` no significa habilitado** aunque sus capacidades hijas aparezcan Available. Se comprueba tambien la cuota MI Standard Series, diferente de cuota VM y SQL Database.

```powershell
.\scripts\find-region-options.ps1 -SubscriptionId $sub `
  -ReportPath .\.artifacts\region-options.json |
  Format-Table Location, VmSize, ComputeAllowed, SqlStatus, SqlMiFreeVcores, Allowed
```

La comparacion cubre nueve regiones USA y dos Canada. West US 2 y East US 2 permiten determinados nodos, pero SQL esta restringido; South Central US admite SQL pero tiene cuota MI cero. Canada no ofrecio una combinacion completa. Ver `VALIDACION.md` y el reporte para los motivos por region.

`-Zones @()` es modo regional (predeterminado); `-Zones @('1')` fija una zona y **no es equivalente**. Se mantiene soporte opcional de 1-3 zonas, sujeto a nueva validacion. Los scripts usan parametros `-Location`, `-NodeVmSize` y `-Zones`; `main.bicepparam` usa `AUTOS_LOCATION`, `AUTOS_NODE_VM_SIZE` y `AUTOS_ZONES` (vacio para regional). El despliegue nunca sustituye region/SKU ni reduce zonas silenciosamente.

`deploy-infra.ps1` detecta y reutiliza el NSG y la tabla de rutas SQL existentes para no reemplazar entradas administradas por Network Intent Policy; solo actualiza nuestras reglas SQL hijas. Para usar `main.bicepparam` directamente, son obligatorias `AUTOS_REUSE_SQL_NSG` y `AUTOS_REUSE_SQL_ROUTES` (`true`/`false` segun existencia comprobada por separado). No borrar reglas/rutas del servicio para resolver un conflicto; seguir el procedimiento de reintento de la guia.

## Validacion y limites

Ver `VALIDACION.md` para evidencia de la ejecucion local. Esta entrega **no** incluye una imagen construida, infraestructura aprovisionada, datos cargados en un MI real ni pruebas end-to-end en Azure. Esas comprobaciones estan automatizadas para ejecutarse cuando existan recursos y conectividad.

Checkov analiza el ARM generado por Bicep. `.checkov.yml` documenta seis exclusiones: IP ranges publicos en cluster privado; cuarentena sin pipeline verificador; discos OS Managed de 128 GB; Container Insights omitido a favor de diagnostics; rotacion CSI sin secretos/CSI; y el flag heredado de redundancia ACR, que ya no controla el comportamiento del servicio. Son excepciones revisables, **no certificacion de seguridad**. No se omiten controles de TLS SQL, red privada ni identidad.

HTTP transmite datos sin cifrado y WAF Detection registra, pero no bloquea. Para produccion cambiar a HTTPS/Prevention, identidad individual y autorizacion, proteccion de pagos, observabilidad de workloads, prueba de restauracion, SQL HA, politicas de imagenes y red de administracion gestionada.

### Documentacion de decisiones Azure

- [AKS privado](https://learn.microsoft.com/azure/aks/private-clusters), [zonas](https://learn.microsoft.com/azure/aks/reliability-availability-zones-configure), [ILB](https://learn.microsoft.com/azure/aks/internal-lb) y [Workload Identity](https://learn.microsoft.com/azure/aks/workload-identity-overview).
- [Redundancia automatica de ACR](https://learn.microsoft.com/azure/container-registry/zone-redundancy).
- [Limites SQL MI](https://learn.microsoft.com/azure/azure-sql/managed-instance/resource-limits), [red y TDS](https://learn.microsoft.com/azure/azure-sql/managed-instance/connectivity-architecture-overview), [identidad Entra](https://learn.microsoft.com/azure/azure-sql/database/authentication-azure-ad-user-assigned-managed-identity) y [ARM MI](https://learn.microsoft.com/azure/templates/microsoft.sql/2023-08-01/managedinstances).
- [ACR Private Link](https://learn.microsoft.com/azure/container-registry/container-registry-private-endpoints) y [WAF Detection](https://learn.microsoft.com/azure/web-application-firewall/ag/ag-overview).
