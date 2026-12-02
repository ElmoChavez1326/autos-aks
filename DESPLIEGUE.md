# Despliegue desde Visual Studio Code: West US 3 sin zonas explicitas

## 1. Opcion elegida y alcance

Consulta del 27 de noviembre de 2026 para la suscripcion seleccionada: **West US 3 (`westus3`)** con `Standard_D4s_v4`; alternativas `Standard_D4ds_v4` y `Standard_D4as_v4`. Las tres tienen 4 vCPU y 16 GiB. SQL MI `GP_Gen5`, 4 vCores, 32 GB, `LicenseIncluded`, sin redundancia zonal y backups LRS/7 dias.

`availabilityZones: []` crea un pool System **regional**, inicialmente un nodo, autoscale 1-2. Requiere **12 vCPU libres**: dos nodos maximos mas uno de surge. No exige una zona ni spread/afinidad zonal en los pods; conserva tres replicas y PDB minimo dos.

No se garantiza una unica zona fisica ni se desactiva la disponibilidad interna de los servicios administrados. ACR tiene redundancia automatica en regiones compatibles y no admite desactivarla mediante su flag heredado. Gateway/IP no reciben una seleccion zonal. Esto elimina la dependencia de SKUs zonales sin prometer ausencia de toda redundancia interna de Azure.

La evidencia de consultas esta en `VALIDACION.md`, `infra\deployment-options.json` y `.artifacts\region-options.json`. No se ejecuto ARM validate/what-if ni aprovisionamiento real. Las consultas no reservan capacidad: volver a ejecutar preflight antes de desplegar.

## 2. Abrir la carpeta y preparar herramientas

En VS Code: **Archivo > Abrir carpeta** y seleccionar `autos-aks` dentro de tu carpeta de usuario (`$HOME`). Abrir terminal **PowerShell 7**. Si ya tienes el proyecto, no necesitas clonarlo de nuevo. Para otro equipo:

```powershell
Set-Location $HOME
git clone https://github.com/techavez_microsoft/autos-aks.git
```

Instalar previamente Azure CLI, Python 3.12+, PowerShell 7, Docker Desktop en modo Linux y [ODBC Driver 18 para SQL Server](https://learn.microsoft.com/sql/connect/odbc/download-odbc-driver-for-sql-server). Docker debe estar arrancado.

```powershell
Set-Location (Join-Path $HOME 'autos-aks')
$PSVersionTable.PSVersion
az version
python --version
docker info --format '{{.OSType}}' # Debe mostrar linux.
Get-OdbcDriver -Name '*ODBC Driver 18 for SQL Server*'
az bicep version
```

Si falta Bicep: `az bicep install`. Si faltan kubectl o kubelogin, instalarlos con Azure CLI:

```powershell
$tools = Join-Path $env:LOCALAPPDATA 'AutosTools'
New-Item -ItemType Directory -Path $tools -Force | Out-Null
az aks install-cli --install-location "$tools\kubectl.exe" `
  --kubelogin-install-location "$tools\kubelogin.exe"
$env:PATH = "$tools;$env:PATH"
kubectl version --client
kubelogin --version
```

Ese PATH solo dura en la terminal actual; repetir su asignacion al abrir otra.

```powershell
# Omitir la creacion si .venv ya existe.
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r .\app\requirements-dev.txt
python -m playwright install chromium
.\scripts\validate-local.ps1 -Browser
```

Detenerse si falla la validacion. SQLite local no es el SQL de Azure y los datos locales no se copian al contenedor.

## 3. Autenticarse y elegir suscripcion, grupo y red de administracion

Se requiere Contributor y capacidad de asignar Azure RBAC (por ejemplo Role Based Access Control Administrator) en el alcance correspondiente. El operador debe ser miembro de un grupo Entra existente que administrara AKS y SQL. El rol de tenant para Directory Readers es independiente.

```powershell
az login
az account list --query "[].{nombre:name,id:id}" --output table
$sub = '<ID-de-la-suscripcion>'
az account set --subscription $sub
az account show --query '{nombre:name,id:id,state:state}' --output table

$nombreGrupo = '<nombre-del-grupo-Entra-existente>'
az ad group show --group $nombreGrupo --query '{nombre:displayName,id:id}' --output table
$grupo = az ad group show --group $nombreGrupo --query id --output tsv

$region = 'westus3'
$sku = 'Standard_D4s_v4'
$zonas = @()
$rg = 'rg-autos-dev-wus3'
$cidrAdmin = '<CIDR-PRIVADO-del-runner-o-red-VPN>'
```

Ejemplo de CIDR: `10.70.19.0/24` **solo si** el runner realmente esta en esa subred. No poner una IP publica ni mantener un CIDR ficticio. Debe haber rutas entre el runner y `10.70.0.0/16`, y los rangos no deben solaparse con la red local/VPN. El script restringe bootstrap SQL a ese CIDR.

Los comandos `az ad ...` son de tenant y no aceptan `--subscription`.

## 4. Registrar proveedores necesarios

Solo cambia metadatos de la suscripcion, sin crear instancias. `Microsoft.Sql` ya se registro con autorizacion durante la comprobacion; el bloque es reutilizable y no vuelve a registrarlo si esta listo.

```powershell
$providers = @(
  'Microsoft.Compute', 'Microsoft.Network', 'Microsoft.ManagedIdentity',
  'Microsoft.ContainerService', 'Microsoft.ContainerRegistry',
  'Microsoft.OperationalInsights', 'Microsoft.Insights',
  'Microsoft.Sql', 'Microsoft.PolicyInsights'
)
foreach ($provider in $providers) {
  $estado = az provider show --subscription $sub --namespace $provider `
    --query registrationState --output tsv
  if ($LASTEXITCODE -ne 0) { throw "No se pudo consultar $provider" }
  if ($estado -ne 'Registered') {
    az provider register --subscription $sub --namespace $provider --wait
    if ($LASTEXITCODE -ne 0) { throw "No se pudo registrar $provider" }
  }
}
```

Sin registro SQL, su API puede devolver `SubscriptionNotFound` aunque la suscripcion exista. El preflight ahora lo detecta antes.

### 4.1. Registrar EncryptionAtHost

El pool AKS exige cifrado en host. La compatibilidad del SKU no implica que esta caracteristica este registrada para la suscripcion.

```powershell
az feature register --subscription $sub --namespace Microsoft.Compute --name EncryptionAtHost
if ($LASTEXITCODE -ne 0) { throw 'No se pudo solicitar EncryptionAtHost' }

az feature show --subscription $sub --namespace Microsoft.Compute --name EncryptionAtHost `
  --query properties.state --output tsv
```

Repetir la consulta hasta que devuelva **Registered**; Registering/Pending no son suficientes. Si requiere aprobacion, consultar al administrador o soporte. Una vez Registered:

```powershell
az provider register --subscription $sub --namespace Microsoft.Compute --wait
if ($LASTEXITCODE -ne 0) { throw 'No se pudo actualizar Microsoft.Compute' }
```

No crea VMs ni desactiva cifrado. El preflight ahora verifica el registro antes de consultar el grupo Entra. Para un intento fallido con `SubscriptionNotEnabledEncryptionAtHost`, completar este paso y repetir preflight, PlanOnly y despliegue incremental en el mismo RG; no eliminar recursos ni lanzar un segundo despliegue mientras haya operaciones activas.

## 5. Revalidar region, SKU y cuota

```powershell
.\scripts\preflight.ps1 -SubscriptionId $sub -AdminGroupObjectId $grupo `
  -Location $region -NodeVmSize $sku -Zones $zonas
```

Debe devolver West US 3, el SKU elegido, `Zones` vacio, margen Compute 12 y al menos 4 vCores MI libres. Selecciona automaticamente un patch AKS GA regional (en la consulta: `1.36.5`).

Si falla el SKU, no omitir el control. Recomparar:

```powershell
.\scripts\find-region-options.ps1 -SubscriptionId $sub `
  -Locations @('westus3') -ReportPath .\.artifacts\region-options-recheck.json |
  Format-Table Location, VmSize, ComputeAllowed, SqlStatus, SqlMiFreeVcores, Allowed
```

Sin `-Locations` compara once regiones comerciales USA/Canada. La consulta global de SKU puede tardar varios minutos. Una opcion `Allowed=True` pasa los controles publicados, no garantiza capacidad fisica ni permisos ARM.

Para usar una alternativa, cambiar `$sku = 'Standard_D4ds_v4'` o `Standard_D4as_v4` y repetir preflight. Canada, West US 2 y East US 2 no se deben elegir solo porque publican un servicio: la suscripcion mostro restricciones. South Central US requiere cuota MI adicional.

## 6. Crear el RG y validar ARM antes de recursos facturables

`-PlanOnly` necesita un RG existente. Crear solo el contenedor RG no aprovisiona AKS/SQL/Gateway.

```powershell
az group create --subscription $sub --name $rg --location $region `
  --tags environment=development workload=autos --output none
if ($LASTEXITCODE -ne 0) { throw 'No se pudo crear el resource group' }

.\scripts\deploy-infra.ps1 -SubscriptionId $sub -AdminGroupObjectId $grupo `
  -ResourceGroup $rg -Location $region -NodeVmSize $sku -Zones $zonas `
  -BootstrapCidr $cidrAdmin -PlanOnly
```

Este paso ejecuta preflight, ARM validate y what-if. Revisar denegaciones por Azure Policy, permisos, nombres y cambios propuestos. No continuar si falla. Usar un RG nuevo evita mezclar el intento anterior de Canada con este entorno.

### 6.1. Reintento cuando SQL MI ya existe

El script detecta por separado `nsg-autos-dev-sqlmi` y `rt-autos-dev-sqlmi` en el RG. Si existen, no redespliega sus recursos padre: solo mantiene nuestras reglas SQL como recursos hijos. Esto conserva las reglas y rutas que SQL MI agrega mediante Network Intent Policy.

Si un intento anterior fallo con `ConflictWithNetworkIntentPolicy`, no eliminar MI, delegacion, NSG, rutas ni entradas `Microsoft.Sql-managedInstances_UseOnly_*`. Repetir el paso 6 con `-Verbose`: para este entorno debe indicar `Reutilizar NSG SQL: True; tabla de rutas SQL: True`. Mantener el CIDR original correcto y revisar el what-if antes de repetir el despliegue incremental del paso 7.

## 7. Aprovisionar infraestructura

Este paso **crea recursos facturables** y pide confirmacion:

```powershell
.\scripts\deploy-infra.ps1 -SubscriptionId $sub -AdminGroupObjectId $grupo `
  -ResourceGroup $rg -Location $region -NodeVmSize $sku -Zones $zonas `
  -BootstrapCidr $cidrAdmin
```

SQL MI puede tardar horas. El despliegue es incremental; no crear otro entorno para acelerar un despliegue aun activo. En otra terminal:

```powershell
az deployment group show --subscription $sub --resource-group $rg `
  --name autos-dev --query properties.provisioningState --output tsv
```

Tras `Succeeded`, cargar los outputs:

```powershell
$out = az deployment group show --subscription $sub --resource-group $rg `
  --name autos-dev --query properties.outputs --output json | ConvertFrom-Json
$out.publicUrl.value
$out.location.value
$out.availabilityZones.value # Vacio: modo regional.
```

## 8. Preparar acceso privado y DNS

La infraestructura se despliega por ARM desde Internet. **Build/push, bootstrap SQL y kubectl necesitan conectividad privada**. Conectar VS Code/equipo por VPN/ExpressRoute o ejecutar los siguientes pasos desde un runner Windows ya conectado a la VNet.

El proyecto no crea VPN, jumpbox ni DNS Resolver. Si no existen, detener aqui la publicacion y preparar esa conectividad con el equipo de red; no abrir ACR, SQL ni el API AKS al publico.

Desde una red enlazada se necesitan rutas/peering y resolucion de las zonas privadas AKS y `privatelink.azurecr.io`, mediante vinculos VNet y un reenviador/Private Resolver adecuado. No usar directamente `168.63.129.16` como DNS desde un equipo fuera de Azure.

```powershell
$api = az aks show --subscription $sub --resource-group $rg `
  --name $out.aksName.value --query privateFqdn --output tsv
Resolve-DnsName $api
Resolve-DnsName $out.acrLoginServer.value
Resolve-DnsName $out.sqlServer.value
Test-NetConnection $api -Port 443
Test-NetConnection $out.acrLoginServer.value -Port 443
Test-NetConnection $out.sqlServer.value -Port 1433
```

Los nombres deben resolver a IP privada y los TCP deben funcionar. El runner privado necesita tambien salida HTTPS hacia identidad, registro y plataforma.

## 9. Conceder permisos de registro y directorio

Un administrador con permisos Azure RBAC concede `AcrPush` al operador que ejecutara Docker push:

```powershell
$operador = az ad signed-in-user show --query id --output tsv
$acrId = az acr show --subscription $sub --name $out.acrName.value `
  --query id --output tsv
az role assignment create --subscription $sub --assignee-object-id $operador `
  --assignee-principal-type User --role AcrPush --scope $acrId --output none
```

La identidad de SQL MI necesita resolver objetos Entra para crear el usuario de la aplicacion. Un administrador de tenant con Privileged Role Administrator activo (o permisos equivalentes) ejecuta:

```powershell
.\scripts\grant-sql-directory-readers.ps1 -SubscriptionId $sub -ResourceGroup $rg
```

El script solicita confirmacion para Directory Readers; no es Azure RBAC. Si la organizacion ya tiene permisos Graph minimos aprobados, aplicarlos mediante su proceso en lugar de conceder un rol mas amplio. Volver despues a la sesion del operador miembro del grupo administrador SQL/AKS. Esperar propagacion de permisos antes del bootstrap.

## 10. Construir imagen, cargar datos y desplegar aplicacion

Desde el equipo/runner privado, con Docker Linux y ODBC 18 disponibles:

```powershell
az account set --subscription $sub
.\scripts\deploy-app.ps1 -SubscriptionId $sub -ResourceGroup $rg `
  -Python .\.venv\Scripts\python.exe
```

El script comprueba endpoints privados, ejecuta pruebas, construye Linux/amd64, publica en ACR, despliega por digest, y hace bootstrap SQL con la identidad del operador. Crea schema, seed y usuario Workload Identity con DML solo en tablas de la app (sin `db_owner` ni DDL para el pod).

Datos iniciales sinteticos: 18 productos, nueve autos disponibles, un auto vendido en garaje y ocho repuestos. El seed es idempotente y no restituye inventario comprado. Se mantienen CAD y horario comercial Toronto aunque los servidores esten en USA.

Despues aplica namespace, ejecuta dry-run de servidor, espera rollout, valida SQL desde un pod con rollback y hace smoke HTTP. En modo regional no exige etiquetas/distribucion de zonas.

## 11. Verificar el sitio y operar kubectl

```powershell
.\scripts\smoke.ps1 -BaseUrl $out.publicUrl.value
Start-Process $out.publicUrl.value
```

Probar catalogo, compra simulada, garaje, citas/cancelacion y compra de partes desde el navegador. No introducir datos personales ni medios de pago reales.

`deploy-app.ps1` elimina su kubeconfig temporal. Para inspeccion manual obtener credenciales nuevamente, sin `--admin`:

```powershell
az aks get-credentials --subscription $sub --resource-group $rg --name $out.aksName.value
kubelogin convert-kubeconfig -l azurecli
kubectl get nodes -o wide
kubectl -n autos get pods,service,pdb
kubectl -n autos logs deployment/autos-web --tail=80
kubectl -n autos exec deployment/autos-web -- python verify_sql.py
```

La URL web y los probes son HTTP. Azure/identidad/ACR usan HTTPS y SQL TDS con TLS; no convertirlos a HTTP. WAF Detection registra, no bloquea. Detener compute de AKS o MI no elimina la facturacion de gateway, registro, discos u otros recursos.

## 12. Parametros alternativos y errores frecuentes

Los scripts usan `-Location`, `-NodeVmSize` y `-Zones`; no leen variables `AUTOS_*`. Para despliegues CLI directos mediante `main.bicepparam`, las variables son:

```powershell
$env:AUTOS_LOCATION = 'westus3'
$env:AUTOS_NODE_VM_SIZE = 'Standard_D4s_v4'
$env:AUTOS_ZONES = '' # Vacio = regional; no dejar un valor anterior 1,2,3.
$env:AUTOS_ADMIN_GROUP_ID = $grupo
$env:AUTOS_ADMIN_GROUP_NAME = $nombreGrupo
$env:AUTOS_BOOTSTRAP_CIDR = $cidrAdmin
# AUTOS_KUBERNETES_VERSION: usar el patch GA que devuelve preflight.
```

El archivo `main.bicepparam` requiere ademas `AUTOS_REUSE_SQL_NSG` y `AUTOS_REUSE_SQL_ROUTES`, con valores `true` o `false`. Antes de establecerlos, comprobar la existencia de cada recurso por separado en el RG destino: `true` si existe; `false` solo si no existe. No tienen valores predeterminados para evitar reemplazar accidentalmente recursos administrados. Se recomienda `deploy-infra.ps1`, que realiza esta deteccion automaticamente y no necesita esas variables de entorno.

| Error | Accion |
|---|---|
| `NotAvailableForSubscription`, tipo Location | Otra combinacion publicada como viable o soporte regional; no omitir preflight |
| Restriccion solo de zonas | `-Zones @()` evita pedir asignacion zonal; requiere que Location y cuota permitan modo regional |
| SQL `status=Visible` | Provisionamiento SQL restringido aunque hijos digan Available; soporte o region habilitada |
| Cuota MI Standard Series < 4 | Solicitar cuota especifica de MI; cuota VM y cuota SQL Database no la reemplazan |
| PlanOnly requiere RG | Ejecutar el paso 6, no eliminar `-PlanOnly` para intentar saltar la validacion |
| `ConflictWithNetworkIntentPolicy` | Seguir 6.1 con la plantilla corregida; conservar las reglas/rutas administradas por SQL MI |
| DNS publico o timeout privado | Revisar VPN, rutas y reenvio DNS; no habilitar endpoints publicos |
| Error Entra/Graph al crear usuario | Revisar grupo administrador, permisos de la identidad MI y propagacion |

No copiar una version antigua de los parametros de Canada Central. `infra\deployment-options.json` describe la seleccion actual y el preflight siempre vuelve a consultar Azure.
