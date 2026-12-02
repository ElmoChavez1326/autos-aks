# Evidencia y alcance de validacion

## Incidente del 28 de noviembre de 2026: Network Intent Policy de SQL MI

El reintento fallo en `network` con **ConflictWithNetworkIntentPolicy**. La plantilla enviaba el NSG SQL con solo nuestras dos reglas y la tabla SQL con `routes: []`, intentando reemplazar las entradas agregadas por SQL MI. Al desaparecer los Allow obligatorios, el Deny 1433 tambien entraba en conflicto con health probes y trafico interno.

Las consultas de solo lectura confirmaron que el NSG y la tabla conservan las entradas `Microsoft.Sql-managedInstances_UseOnly_*`. No se eliminaron ni modificaron. Se cambio `network.bicep` para crear esos padres solo cuando no existen y administrar nuestras dos reglas como recursos hijos. `deploy-infra.ps1` detecta cada padre por separado antes de ARM validate/what-if/create. Los parametros obligatorios `reuseSqlNsg` y `reuseSqlRoutes` evitan que los despliegues directos omitan accidentalmente esta decision. Se mantiene la restriccion de clientes SQL y la delegacion MI.

Comprobaciones realizadas: **14 pruebas de preflight/despliegue correctas**, incluyendo las cuatro combinaciones de existencia NSG/rutas y PlanOnly sin RG; Bicep compilado y parametros booleanos nuevos/existentes compilados. Checkov sobre ARM: **36 correctos, cero fallidos**, con las seis exclusiones previas.

Se ejecutaron **ARM validate del modulo de red y de la plantilla principal**, ambos correctos, con los parametros del intento real y reutilizacion SQL activada. El **what-if del modulo de red** confirmo que NSG/route table SQL no reciben PUT ni eliminacion y que nuestras dos reglas no cambian. La VNet presenta diferencias de propiedades calculadas/valores predeterminados en la vista previa; no se interpreto el what-if como prueba de aplicacion efectiva. Evidencia: `.artifacts\sql-network-validation.json`, `.artifacts\sql-network-main-validation.json` y `.artifacts\sql-network-what-if.json`.

No se ejecutaron create/update/delete en Azure durante esta correccion ni se reintento el despliegue. El exito del siguiente aprovisionamiento queda pendiente de la ejecucion del usuario. Guias actualizadas: `PASO-A-PASO.md` (8.1) y `DESPLIEGUE.md` (6.1).

## Incidente del 28 de noviembre de 2026: registro EncryptionAtHost

El despliegue `autos-dev` en `rg-autos-dev-wus3` fallo en la validacion previa de AKS. La consulta de operaciones ARM revelo el error interno **SubscriptionNotEnabledEncryptionAtHost**; `az feature show` confirmo `Microsoft.Compute/EncryptionAtHost` en estado **NotRegistered**. No es una restriccion de zona, SKU ni cuota. El modulo `compute` no llego a registrarse como despliegue hijo consultable; el detalle se obtuvo de las operaciones del despliegue padre.

La consulta posterior mostro `database`, `gateway`, `registry`, `network`, `identities` y `observability` con estado **Succeeded**, mientras `autos-dev` estaba **Failed**. Por tanto ya existe infraestructura parcial aprovisionada por el intento del usuario; las afirmaciones de ausencia de recursos en las evaluaciones previas describen exclusivamente aquel momento. Succeeded es estado de aprovisionamiento, no una prueba de salud funcional.

Se agrego comprobacion explicita del registro a `scripts\preflight.ps1`, sin registrar automaticamente caracteristicas ni desactivar cifrado. Correccion documentada en `PASO-A-PASO.md` (6.1) y `DESPLIEGUE.md` (4.1): solicitar registro, esperar Registered y volver a registrar Microsoft.Compute antes de repetir PlanOnly/despliegue incremental en el mismo RG.

Validacion del cambio: **12 pruebas de preflight correctas**, incluyendo estados Registered, NotRegistered y Registering; sintaxis del script y bloques PowerShell de ambos manuales correcta. No se repitieron pruebas de aplicacion o Bicep porque no cambiaron.

Con autorizacion explicita del usuario se ejecuto `az feature register --namespace Microsoft.Compute --name EncryptionAtHost`, se espero **Registered** y despues `az provider register --namespace Microsoft.Compute --wait`, siempre con la suscripcion explicita. Las consultas finales confirmaron **Registered** para la caracteristica y el proveedor. No se reintento el despliegue ni se modificaron los recursos existentes. La comprobacion completa de ARM y el resultado del reintento siguen pendientes.

## Estado actual: USA/Canada, modo regional sin zonas explicitas

Se consultaron once regiones comerciales (nueve USA y dos Canada), el inventario global Compute de **75.023 registros SKU**, cuotas Compute, versiones AKS GA y catalogos regionales de gateway/IP, ACR, AKS y Log Analytics. La busqueda ampliada reviso tamanos D/DC/E/EC/F x64 Gen2 de 2-32 vCPU con cifrado en host para no limitarse a cuatro SKUs hipoteticos.

Con autorizacion explicita se registro **Microsoft.Sql** (antes NotRegistered); no se aprovisiono ninguna instancia. Esto permitio consultar capacidades y cuotas MI reales. El estado SQL regional se comprueba antes de aceptar capacidades hijas: **Visible no significa Available**.

| Region | Compute para candidatos | Estado SQL | Cuota MI Standard libre | Resultado conjunto |
|---|---|---|---:|---|
| West US 3 | D4s_v4, D4ds_v4, D4as_v4 permitidos | Available | 960 | Tres opciones viables segun consultas |
| West US 2 | Hay candidatos permitidos | Visible/restringido | 0 | No viable |
| East US 2 | Hay candidatos v6 permitidos | Visible/restringido | 0 | No viable |
| South Central US | Hay candidatos v6 permitidos | Available | 0 | No viable por cuota MI |
| Central US | Sin candidatos permitidos | Available | 960 | No viable por Compute |
| West Central US | Sin candidatos permitidos | Available | 0 | No viable |
| Canada East | Sin candidatos permitidos | Available | 960 | No viable por Compute |
| Canada Central | Sin candidatos permitidos | Visible/restringido | 0 | No viable |
| East US | Sin candidatos permitidos | Visible/restringido | 0 | No viable |
| North Central US | Sin candidatos permitidos | Visible/restringido | 0 | No viable |
| West US | Sin candidatos permitidos | Visible/restringido | 0 | No viable |

`scripts\find-region-options.ps1` consolido **77 combinaciones** de siete candidatos y once regiones, con tres resultados Allowed=True. El inventario SKU se reutilizo de la consulta real de esta tarea; el reporte distingue su timestamp de snapshot de las consultas posteriores de cuota/AKS/SQL/catalogo. Evidencia persistente: `.artifacts\region-options.json`.

Seleccion: **westus3 + Standard_D4s_v4 + availabilityZones=[]**. D4s_v4 y D4ds_v4 no tienen restricciones y disponen de 100 vCPU libres de familia, con 100 regionales; D4as_v4 tiene 50 libres de familia y solo restricciones de zona, no de Location. Los tres necesitan margen 12. SQL MI publica GP_Gen5 standalone, LicenseIncluded, 4 vCores y almacenamiento desde 32 GB, con 960 vCores Standard Series libres. Cuotas de gateway e IP publica en West US 3: limite 1000, uso 0.

No se ejecutaron ARM validate/what-if, ni se crearon AKS/MI/ACR/Gateway ni se cargo seed en Azure. Las consultas no garantizan capacidad fisica, Azure Policy, permisos del operador o exito de aprovisionamiento; esos pasos estan en `DESPLIEGUE.md`. La cuota SQL Database o sus tokens gratuitos no se interpretaron como cuota SQL MI.

El modo regional omite zonas de pools/gateway/IP y elimina afinidad/spread zonal de los pods. SQL conserva `zoneRedundant=false`. La redundancia interna automatica de ACR no se puede desactivar en regiones compatibles: se omite su flag heredado y se documenta la excepcion CKV_AZURE_233, ademas de las cinco excepciones previas.

Validacion local final ejecutada con `.\scripts\validate-local.ps1`: **26 pruebas descubiertas, 25 correctas y una de navegador omitida**, sintaxis PowerShell correcta, dependencias sin conflictos y siete objetos Kubernetes validos para cada perfil de cero, una, dos y tres zonas. Checkov sobre ARM compilado: **30 controles correctos y cero fallidos**, con seis IDs excluidos explicitamente en `.checkov.yml`. Ejecucion completa con exit 0; salida persistida en `.artifacts\regional-validation.log`.

Se compilo `main.bicepparam` para zonas vacias, `1`, `1,3` y `1,2,3`, comprobando los valores efectivos West US 3/D4s_v4 y cada array de zonas. Los predeterminados ARM coinciden con `infra\deployment-options.json`; ambos JSON de opciones y plan se leen correctamente. Los 18 bloques PowerShell de `DESPLIEGUE.md` pasan analisis de sintaxis sin ejecutar sus comandos. Se elimino el archivo temporal de parametros ficticios. Estos controles no sustituyen ARM validate/what-if ni las pruebas sobre infraestructura desplegada.

Las secciones siguientes son evidencia historica de versiones anteriores y no describen los valores predeterminados actuales.

## Validacion inicial sin crear recursos

Entorno Windows, Python 3.14.3, Azure CLI 2.93.0, Bicep 0.49.2, Checkov 3.4.5 y Chromium mediante Playwright. El contenedor declara Python 3.12 y requiere validacion de build en el runner Docker.

Comando reproducible desde la raiz:

```powershell
.\scripts\validate-local.ps1 -Browser
```

Salida relevante real:

```text
PowerShell syntax: PASS
Ran 11 tests
OK
No broken requirements found.
Kubernetes schemas v1.34.0 strict: 7 objetos validos. No equivale a server-side dry run.
arm scan results:
Passed checks: 29, Failed checks: 0, Skipped checks: 0
Validacion local completa. No se construyo imagen Docker ni se accedio a un AKS/SQL MI desplegados.
```

Ejecucion completa: **exit 0**. El numero de skipped de Checkov no incluye los cinco IDs filtrados mediante `.checkov.yml`; no significa que se hayan aplicado todos los controles de Checkov. El primer analisis sin exclusiones detecto controles que se corrigieron y cinco decisiones de desarrollo que se documentaron. Se analiza ARM compilado porque el parser directo de Bicep produjo una limitacion de parsing.

Compilacion ejecutada:

```powershell
az bicep build --file .\infra\main.bicep --outfile .\infra\main.json
```

Resultado: sin errores ni warnings del compilador, **exit 0**. No equivale a validacion del proveedor ARM ni a prueba de aprovisionamiento.

Scan ejecutado con el interprete aislado (el entrypoint Windows instalado no selecciona automaticamente el venv):

```powershell
.\.venv\Scripts\python.exe .\.venv\Scripts\checkov -d .\infra --config-file .\.checkov.yml --quiet
```

Resultado: **29 passed, 0 failed, 0 parsing errors, exit 0**. Cinco exclusiones documentadas en `.checkov.yml` y README; el analizador tiene cobertura limitada y no sustituye revision ni pruebas sobre Azure.

### Que prueban los once casos

Diez pruebas de backend sobre bases SQLite aisladas: filtros y compatibilidad; pedido idempotente y precios de servidor; cantidades invalidas; rollback de stock; compra concurrente del mismo auto; seed que no repone autos vendidos; validacion temporal; propiedad del vehiculo; cancelacion/reprogramacion; cupo de tres bahias; rutas, assets y salud.

Un caso de navegador Chromium sobre un servidor HTTP local real: carga de catalogo, compra de auto, aparicion en garaje, cita y cancelacion, filtro de repuestos por auto, compra de repuesto y comprobacion de layout movil y ausencia de errores JavaScript. El servidor temporal se detiene y las bases de prueba se eliminan al terminar.

La consulta de SKU realizada en la entrega inicial correspondia a otro tamano/contexto de suscripcion y no acredita disponibilidad del predeterminado actual. Se consultaron versiones AKS y capacidades regionales SQL (GeneralPurpose). No se verifico cuota/capacidad efectiva SQL ni se reservaron recursos.

Tambien se compilo `main.bicepparam` con valores ficticios de validacion (**exit 0**) y se cargo una base SQLite persistente en `app\autos.db`: **18 productos, 9 autos disponibles y 1 vehiculo vendido**. Se elimino el archivo de parametros ficticios para evitar usarlo por error. La base local no se incluye en la imagen Docker.

## Actualizacion a Standard_DC4ads_v5

Se actualizaron los valores predeterminados de Bicep, parametros y scripts a `Standard_DC4ads_v5`, de la familia `standardDCADSv5Family`: 4 vCPU y 16 GiB por nodo. Se conservan Canada Central, tres pools zonales, AzureLinux y discos OS Managed de 128 GB. Segun la documentacion oficial de AKS, Azure Linux 3.0 admite CVM; seleccionar un tamano compatible activa CVM sin flag independiente.

Consultas reales de solo lectura en la suscripcion objetivo: cuota de familia y regional con limite 100, uso 0; el margen calculado es 36 vCPU. No obstante, la consulta exacta `az vm list-skus --location canadacentral --resource-type virtualMachines --size Standard_DC4ads_v5 --all` devolvio `[]`; una segunda consulta sin filtro de tamano y filtrada por familia tampoco encontro resultados. **No se confirma disponibilidad en la region ni en las tres zonas.** El preflight conserva el bloqueo por SKU ausente o restringido. No se registraron proveedores ni se solicitaron cuotas ni se crearon recursos.

La compatibilidad efectiva del pool CVM y cifrado en host sigue pendiente de validacion ARM y aprovisionamiento. La compilacion local no demuestra soporte del proveedor ni capacidad disponible.

Validacion local ejecutada despues del cambio:

```powershell
.\.venv\Scripts\python.exe -m unittest discover -s .\app\tests -p 'test_*sku.py' -v
.\.venv\Scripts\python.exe -m unittest discover -s .\app\tests -p 'test_cli_wrapper.py' -v
```

Resultado: **4 pruebas de SKU y 2 de wrapper CLI correctas, exit 0**. Cubren el predeterminado, override explicito a DC8ads_v5, errores de SKU ausente/restringido y scoping de suscripcion. Las llamadas Azure de estos casos son mocks; no prueban capacidad real.

Tambien se analizaron todos los scripts PowerShell sin errores y se recompilaron `main.bicep` y `main.bicepparam` (**exit 0**). Se comprobo que ambos resultados usan `Standard_DC4ads_v5` por defecto y se elimino el archivo temporal de parametros ficticios. Checkov sobre ARM recompilado: **29 passed, 0 failed, exit 0**, con las mismas cinco exclusiones y avisos por parametros obligatorios sin default (grupo administrador y version AKS). No se repitieron las pruebas de navegador/backend de la entrega inicial porque no se modifico la aplicacion.

## Historico: alternativas Canada Central con tres, dos y una zona

Consulta real de solo lectura en Canada Central: **1.291 SKUs** listados; todos con restriccion regional `NotAvailableForSubscription`. `Standard_DC4ads_v5` y `Standard_DC4as_v5` no aparecen. La suscripcion consultada esta Enabled. La restriccion regional no se elimina reduciendo zonas.

Se ejecuto `scripts\find-node-options.ps1` con los nueve candidatos siguientes y todas las combinaciones `1,2,3`, `1,2`, `1,3`, `2,3`, `1`, `2` y `3`. El resultado persistente esta en `.artifacts\node-options.json`, con timestamp, inventario, cuota requerida y motivos por combinacion.

| SKU | Tres zonas viables | Pares viables | Zonas individuales viables |
|---|---|---|---|
| Standard_DC4ads_v5 | 0/1 (SKU ausente) | 0/3 | 0/3 |
| Standard_D4s_v5 | 0/1 | 0/3 | 0/3 |
| Standard_D4as_v5 | 0/1 | 0/3 | 0/3 |
| Standard_D4ds_v5 | 0/1 | 0/3 | 0/3 |
| Standard_E4s_v5 | 0/1 | 0/3 | 0/3 |
| Standard_F4s_v2 | 0/1 | 0/3 | 0/3 |
| Standard_D4s_v3 | 0/1 | 0/3 | 0/3 |
| Standard_D2s_v3 | 0/1 | 0/3 | 0/3 |
| Standard_D2as_v5 | 0/1 | 0/3 | 0/3 |

**0 de 63 combinaciones viables.** No se selecciono un SKU que supuestamente funcione ni se cambio de region. Se necesita resolver el acceso a SKUs de Canada Central con Azure Support y repetir la comparacion; no basta con tener cuota.

La infraestructura y scripts ahora aceptan 1-3 zonas explicitas, con un pool por zona. Para nodos de cuatro vCPU el margen es 12/24/36 vCPU libres respectivamente. Gateway/IP usan las mismas zonas. Se mantienen tres replicas y PDB 2; `minDomains`, afinidad y verificacion de pods usan las zonas seleccionadas, incluso si es solo la zona 2 o el par 1/3.

`az group exists --name rg-autos-dev` devolvio **false**. No se creo RG ni se ejecuto ARM validate/what-if ni aprovisionamiento. La comparacion SKU/cuota y las pruebas con CLI simulado no demuestran un despliegue funcional.

Validacion local actual ejecutada con `.\scripts\validate-local.ps1`: **exit 0**. Sintaxis PowerShell correcta, 23 pruebas descubiertas (**22 aprobadas y 1 omitida**, navegador no solicitado), dependencias consistentes y siete objetos Kubernetes validos para cada perfil de 1/2/3 zonas. Checkov sobre ARM actualizado: **31 passed, 0 failed**, con las mismas cinco exclusiones; se comprueban cifrado en host y `maxPods: 50` tanto en el pool inicial como en los adicionales. No se anadieron exclusiones.

Se compilo `main.bicepparam` para las siete combinaciones zonales usando un override ficticio de SKU, verificando los valores generados: **7/7 correctos, exit 0**. El archivo temporal se elimino. Las nuevas regresiones verifican cuotas proporcionales a los pools, restricciones regionales que no se pueden eludir, zonas restringidas fuera de la seleccion que no deben bloquearla, parametros ARM, `minDomains`, afinidad y coincidencia de identidades zonales (no solo el numero de zonas). Las llamadas ARM de las regresiones son simuladas.

## Autoevaluacion de entrega inicial

- **PASS:** Bicep compilado y sintaxis PowerShell validada; salidas/exit indicados arriba.
- **PASS con excepciones explicitas:** Checkov sin checks fallidos dentro del conjunto evaluado; cinco exclusiones revisables, sin afirmar certificacion o cobertura de todo el entorno.
- **PASS con excepciones acordadas:** SQL/ACR/AKS privados, identidades administradas y SQL TLS 1.2+, sin secretos en codigo; HTTP web y WAF Detection solicitados; telemetria de plataforma por HTTPS sin AMPLS.
- **N/A:** no se referenciaron recursos existentes ni se modificaron fuentes anteriores.
- **PASS:** IaC bajo `infra\`, modulos bajo `infra\modules\`; app, seed, manifests, scripts y pruebas persistidos en el proyecto.

## Pendiente, deliberadamente no ejecutado

- Build y arranque de imagen Linux: no hay Docker disponible en este equipo.
- `az deployment group validate` y `what-if`: no se recibio un RG/identidades de desarrollo para ejecutar estos pasos y no se crearan recursos para habilitarlos.
- Aprovisionamiento, RBAC, federacion de identidad y conectividad real contra AKS/SQL MI/ACR.
- Carga del seed en una instancia SQL MI real.
- Compatibilidad y concurrencia transaccional sobre el motor SQL real; SQLite local no demuestra semantica de bloqueo de SQL Server.
- Health, DML desde el pod por Workload Identity (con rollback), distribucion real entre zonas y smoke a traves de Application Gateway.

`deploy-infra.ps1` y `deploy-app.ps1` incorporan los pasos ARM, bootstrap, dry-run, SQL y smoke para cuando existan recursos autorizados y conectividad privada. Las compras y citas en nube no se ejecutan automaticamente contra un catalogo compartido: el smoke publico es no destructivo.
