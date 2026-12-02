# Despliegue de Autos desde Visual Studio Code — nivel 100

Guia actualizada el 27 de noviembre de 2026.

Ejecuta un bloque a la vez. Si aparece un error, deten ese paso: no continues hasta corregirlo. Conserva abierta la misma terminal porque las variables no se comparten entre terminales.

## Configuracion que debes utilizar

| Componente | Configuracion |
|---|---|
| Region | West US 3: `westus3` |
| SKU principal | `Standard_D4s_v4` |
| SKUs alternativos | `Standard_D4ds_v4`, `Standard_D4as_v4` |
| Zonas | Array vacio: `@()`; despliegue regional |
| AKS | Privado, contenedores Linux, un nodo inicial y autoscale 1-2 |
| SQL Managed Instance | Privado, General Purpose, 4 vCores, 32 GB, sin redundancia zonal |
| ACR | Privado |
| Publicacion | Application Gateway WAF, HTTP, modo Detection |

No uses los parametros antiguos de Canada Central o `Standard_DC4ads_v5`.

La disponibilidad y las cuotas consultadas no reservan capacidad. El preflight vuelve a comprobarlas. Sin zonas explicitas no significa una unica zona fisica: Azure conserva disponibilidad interna y ACR puede tener redundancia automatica que no se puede desactivar.

## 1. Abrir la carpeta correcta

En Visual Studio Code selecciona **Archivo > Abrir carpeta** y abre:

```text
$HOME\autos-aks
```

Si ya tienes el proyecto, no necesitas clonarlo nuevamente. Para obtenerlo en otro equipo, abre una terminal PowerShell y ejecuta:

```powershell
Set-Location $HOME
git clone https://github.com/techavez_microsoft/autos-aks.git
```

`$HOME` representa tu carpeta de usuario. Abre esa carpeta `autos-aks` desde VS Code.

Abre **Terminal > Nueva terminal** y selecciona **PowerShell 7**, no Windows PowerShell 5.1.

```powershell
Set-Location (Join-Path $HOME 'autos-aks')
$PSVersionTable.PSVersion
Get-ChildItem
```

**Comprobacion:** la version principal de PowerShell es 7 y aparecen `app`, `infra`, `k8s` y `scripts`.

## 2. Comprobar herramientas

Necesitas Azure CLI, Python 3.12 o posterior, Docker Desktop iniciado con contenedores Linux y Microsoft ODBC Driver 18 para SQL Server.

Instaladores oficiales:

- Azure CLI: https://learn.microsoft.com/cli/azure/install-azure-cli-windows
- PowerShell 7: https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows
- Python: https://www.python.org/downloads/windows/
- Docker Desktop: https://docs.docker.com/desktop/setup/install/windows-install/
- ODBC 18: https://learn.microsoft.com/sql/connect/odbc/download-odbc-driver-for-sql-server

Despues de instalar una herramienta, vuelve a abrir VS Code si no aparece en PATH.

```powershell
az version
python --version
docker info --format '{{.OSType}}'
Get-OdbcDriver -Name '*ODBC Driver 18 for SQL Server*'
az bicep version
```

**Comprobacion:** Docker responde `linux` y aparece el controlador ODBC 18.

Solo si falta Bicep:

```powershell
az bicep install
```

Comprueba las herramientas Kubernetes:

```powershell
kubectl version --client
kubelogin --version
```

Solo si falta kubectl o kubelogin:

```powershell
$tools = Join-Path $env:LOCALAPPDATA 'AutosTools'
New-Item -ItemType Directory -Path $tools -Force | Out-Null

az aks install-cli `
  --install-location "$tools\kubectl.exe" `
  --kubelogin-install-location "$tools\kubelogin.exe"

$env:PATH = "$tools;$env:PATH"

kubectl version --client
kubelogin --version
```

Si utilizaste `AutosTools`, repite este bloque al abrir otra terminal:

```powershell
$env:PATH = "$(Join-Path $env:LOCALAPPDATA 'AutosTools');$env:PATH"
```

## 3. Activar Python y validar localmente

Si `.venv` ya existe, solo activalo:

```powershell
.\.venv\Scripts\Activate.ps1
```

Solo si `.venv` no existe, crealo e instala las dependencias:

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r .\app\requirements-dev.txt
python -m playwright install chromium
```

Si PowerShell bloquea la activacion, permite scripts solo en esta terminal:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
.\.venv\Scripts\Activate.ps1
```

Ejecuta:

```powershell
.\scripts\validate-local.ps1 -Browser
```

**Comprobacion:** termina sin errores con `Validacion local completa`.

Si faltan dependencias Python, ejecuta `python -m pip install -r .\app\requirements-dev.txt`. Si falta Chromium, ejecuta `python -m playwright install chromium`. Despues repite la validacion.

Esta validacion no crea recursos Azure. La base SQLite local no es SQL MI y no se copia al contenedor.

## 4. Iniciar sesion y elegir la suscripcion

```powershell
az login

az account list `
  --query "[].{Nombre:name,Id:id,Predeterminada:isDefault}" `
  --output table

$seleccion = Read-Host 'Nombre o ID de la suscripcion a utilizar'
az account set --subscription $seleccion

if ($LASTEXITCODE -ne 0) {
    throw 'No se pudo seleccionar la suscripcion'
}

$sub = az account show --query id --output tsv

az account show `
  --query '{Nombre:name,Estado:state}' `
  --output table
```

**Comprobacion:** es la suscripcion revisada anteriormente y esta `Enabled`. Otra suscripcion puede tener restricciones distintas.

## 5. Definir grupo administrador, region y red

Utiliza un grupo Microsoft Entra existente. Tu usuario debe pertenecer a ese grupo; sera administrador de AKS y SQL.

```powershell
$nombreGrupo = Read-Host 'Nombre del grupo Entra administrador'

$grupo = az ad group show `
  --group $nombreGrupo `
  --query id `
  --output tsv

if ($LASTEXITCODE -ne 0 -or -not $grupo) {
    throw 'No se encontro el grupo Entra'
}

$region = 'westus3'
$sku = 'Standard_D4s_v4'
$zonas = @()
$rg = 'rg-autos-dev-wus3'
```

Los comandos `az ad` son de directorio: **no les agregues `--subscription`**.

### Acceso privado necesario

Para publicar la aplicacion necesitaras una VPN con rutas y DNS privados, o un equipo de administracion ya conectado a la red Azure.

**El proyecto no crea VPN, jumpbox ni DNS Resolver. Antes de crear recursos facturables, confirma como tendras esa conectividad.**

La red de la aplicacion es `10.70.0.0/16`. No debe solaparse con tu red local o VPN.

Define el rango privado real desde el que el equipo de administracion llegara a SQL:

```powershell
$cidrAdmin = Read-Host 'CIDR privado del equipo o red de administracion'
```

Ejemplo: `10.70.19.0/24` sirve solamente si el equipo realmente esta en esa subred. No uses una IP publica ni un CIDR ficticio.

## 6. Registrar proveedores Azure

Necesitas permisos para crear recursos y asignar roles Azure RBAC, por ejemplo Contributor mas Role Based Access Control Administrator en el alcance correspondiente.

```powershell
$providers = @(
    'Microsoft.Compute',
    'Microsoft.Network',
    'Microsoft.ManagedIdentity',
    'Microsoft.ContainerService',
    'Microsoft.ContainerRegistry',
    'Microsoft.OperationalInsights',
    'Microsoft.Insights',
    'Microsoft.Sql',
    'Microsoft.PolicyInsights'
)

foreach ($provider in $providers) {
    $estado = az provider show `
      --subscription $sub `
      --namespace $provider `
      --query registrationState `
      --output tsv

    if ($LASTEXITCODE -ne 0) {
        throw "No se pudo consultar $provider"
    }

    if ($estado -ne 'Registered') {
        az provider register `
          --subscription $sub `
          --namespace $provider `
          --wait

        if ($LASTEXITCODE -ne 0) {
            throw "No se pudo registrar $provider"
        }
    }

    Write-Host "$provider listo"
}
```

**Comprobacion:** todos terminan listos. Esto registra proveedores, no crea instancias. Microsoft.Sql ya se registro durante la revision anterior.

### 6.1. Habilitar EncryptionAtHost

AKS tiene cifrado en host habilitado. Ademas de un SKU compatible, la suscripcion necesita registrar esta caracteristica. No basta con registrar el proveedor Microsoft.Compute.

```powershell
az feature register `
  --subscription $sub `
  --namespace Microsoft.Compute `
  --name EncryptionAtHost

if ($LASTEXITCODE -ne 0) {
    throw 'No se pudo solicitar EncryptionAtHost'
}
```

Consulta el estado; puede tardar varios minutos:

```powershell
az feature show `
  --subscription $sub `
  --namespace Microsoft.Compute `
  --name EncryptionAtHost `
  --query properties.state `
  --output tsv
```

Repite solo la consulta hasta que responda **Registered**. No continues si responde Registering o Pending. Si requiere aprobacion, debe intervenir el administrador o soporte.

Una vez Registered, actualiza el registro del proveedor:

```powershell
az provider register `
  --subscription $sub `
  --namespace Microsoft.Compute `
  --wait

if ($LASTEXITCODE -ne 0) {
    throw 'No se pudo actualizar Microsoft.Compute'
}
```

Esto cambia el registro de la suscripcion, no crea VMs. Conserva el cifrado en host; no lo desactives para saltar la validacion.

## 7. Validar disponibilidad y cuotas

```powershell
.\scripts\preflight.ps1 `
  -SubscriptionId $sub `
  -AdminGroupObjectId $grupo `
  -Location $region `
  -NodeVmSize $sku `
  -Zones $zonas
```

**Comprobacion:** termina sin excepcion y devuelve:

| Campo | Resultado |
|---|---|
| Location | `westus3` |
| VmSize | `Standard_D4s_v4` |
| Zones | Vacio |
| RequiredVcpuHeadroom | `12` |
| SqlMiFreeVcores | Al menos `4` |

Selecciona automaticamente una version Kubernetes GA regional; no fijes una version antigua.

Si falla por el SKU, cambia a una alternativa:

```powershell
$sku = 'Standard_D4ds_v4'
```

Si esa tampoco funciona, prueba:

```powershell
$sku = 'Standard_D4as_v4'
```

**Despues de cada cambio repite el preflight completo. No continues si falla.**

Para volver a consultar las opciones de West US 3:

```powershell
.\scripts\find-region-options.ps1 `
  -SubscriptionId $sub `
  -Locations @('westus3') `
  -ReportPath .\.artifacts\region-options-recheck.json |
  Format-Table Location, VmSize, ComputeAllowed, SqlStatus, SqlMiFreeVcores, Allowed
```

Esta consulta puede tardar varios minutos. `Allowed=True` no garantiza capacidad fisica ni aprobacion de Azure Policy.

## 8. Crear el grupo y revisar ARM

Utiliza el grupo nuevo de West US 3 para no mezclar el intento anterior de Canada.

```powershell
az group create `
  --subscription $sub `
  --name $rg `
  --location $region `
  --tags environment=development workload=autos `
  --output none

if ($LASTEXITCODE -ne 0) {
    throw 'No se pudo crear el grupo de recursos'
}

.\scripts\deploy-infra.ps1 `
  -SubscriptionId $sub `
  -AdminGroupObjectId $grupo `
  -ResourceGroup $rg `
  -Location $region `
  -NodeVmSize $sku `
  -Zones $zonas `
  -BootstrapCidr $cidrAdmin `
  -PlanOnly
```

`-PlanOnly` necesita que el grupo exista. Ejecuta preflight, ARM validate y what-if; no crea AKS, SQL MI o Gateway.

**Comprobacion:** no hay errores de permisos, Policy, cuota o parametros. En un grupo nuevo es normal ver recursos marcados como `Create`.

### 8.1. Si un reintento fallo con ConflictWithNetworkIntentPolicy

SQL MI agrega reglas y rutas obligatorias a su NSG y tabla de rutas. La plantilla anterior intentaba reemplazar esas colecciones en el redespliegue. Azure rechazo la operacion para proteger la instancia.

El codigo actualizado detecta por separado el NSG y la tabla existentes, los reutiliza sin reenviar sus recursos padre y administra solo nuestras dos reglas SQL como recursos hijos. Las reglas internas, health probes y rutas del servicio se conservan; los clientes no autorizados siguen bloqueados en 1433.

No borres SQL MI, la delegacion, las reglas `Microsoft.Sql-managedInstances_UseOnly_*`, el NSG ni la tabla de rutas.

Repite primero:

```powershell
.\scripts\deploy-infra.ps1 `
  -SubscriptionId $sub `
  -AdminGroupObjectId $grupo `
  -ResourceGroup $rg `
  -Location $region `
  -NodeVmSize $sku `
  -Zones $zonas `
  -BootstrapCidr $cidrAdmin `
  -PlanOnly `
  -Verbose
```

En este entorno, Verbose debe informar `Reutilizar NSG SQL: True; tabla de rutas SQL: True`. Si los recursos existen pero aparece False, no continues: revisa sus nombres y permisos de consulta. Conserva el CIDR privado correcto del despliegue anterior.

Si la validacion y el what-if son correctos, ejecuta el paso 9 en el mismo RG. No lances otro intento mientras haya despliegues activos. La actualizacion es incremental; no necesitas crear otro entorno.

## 9. Crear la infraestructura

**Este paso crea recursos facturables.**

```powershell
.\scripts\deploy-infra.ps1 `
  -SubscriptionId $sub `
  -AdminGroupObjectId $grupo `
  -ResourceGroup $rg `
  -Location $region `
  -NodeVmSize $sku `
  -Zones $zonas `
  -BootstrapCidr $cidrAdmin
```

Acepta la confirmacion que presenta PowerShell.

SQL Managed Instance puede tardar varias horas. No lances otro despliegue mientras este siga trabajando.

Para seguirlo, abre Azure Portal > Grupos de recursos > `rg-autos-dev-wus3` > Implementaciones. La implementacion principal se llama `autos-dev`.

Cuando termine, comprueba el estado:

```powershell
az deployment group show `
  --subscription $sub `
  --resource-group $rg `
  --name autos-dev `
  --query properties.provisioningState `
  --output tsv
```

**Comprobacion:** muestra `Succeeded`.

Carga los datos de salida:

```powershell
$out = az deployment group show `
  --subscription $sub `
  --resource-group $rg `
  --name autos-dev `
  --query properties.outputs `
  --output json | ConvertFrom-Json

$out.location.value
$out.publicUrl.value
```

Debe aparecer `westus3` y una URL `http://...`. Un 502 antes de publicar la app no demuestra un fallo de la infraestructura: todavia no hay backend de aplicacion listo.

## 10. Comprobar la conexion privada

Conecta la VPN o utiliza el equipo de administracion privado acordado en el paso 5.

Si cambiaste de equipo, prepara alli proyecto, herramientas y Python. Inicia sesion, define las variables de los pasos 4 y 5 y vuelve a cargar `$out` con el bloque anterior.

```powershell
$api = az aks show `
  --subscription $sub `
  --resource-group $rg `
  --name $out.aksName.value `
  --query privateFqdn `
  --output tsv

Resolve-DnsName $api
Resolve-DnsName $out.acrLoginServer.value
Resolve-DnsName $out.sqlServer.value

Test-NetConnection $api -Port 443
Test-NetConnection $out.acrLoginServer.value -Port 443
Test-NetConnection $out.sqlServer.value -Port 1433
```

**Comprobacion:** los destinos resuelven a IP privada y los tres TCP muestran `TcpTestSucceeded : True`.

Si falla, corrige VPN, rutas, peering o reenvio DNS antes de continuar. Tener VPN conectada no garantiza DNS correcto. No configures directamente `168.63.129.16` como DNS desde fuera de Azure.

El equipo necesita tambien salida HTTPS hacia identidad, registro y plataforma. No habilites endpoints publicos de AKS, ACR o SQL para evitar esta comprobacion.

## 11. Preparar los permisos de publicacion

### 11.1. Permitir subir la imagen a ACR

Ejecuta con el usuario que publicara la imagen y tenga capacidad para asignar roles:

```powershell
$operador = az ad signed-in-user show --query id --output tsv

if ($LASTEXITCODE -ne 0 -or -not $operador) {
    throw 'No se pudo identificar al operador'
}

$acrId = az acr show `
  --subscription $sub `
  --name $out.acrName.value `
  --query id `
  --output tsv

if ($LASTEXITCODE -ne 0 -or -not $acrId) {
    throw 'No se pudo consultar el registro'
}

az role assignment create `
  --subscription $sub `
  --assignee-object-id $operador `
  --assignee-principal-type User `
  --role AcrPush `
  --scope $acrId `
  --output none

if ($LASTEXITCODE -ne 0) {
    throw 'No se pudo conceder AcrPush'
}
```

### 11.2. Permitir a SQL MI resolver identidades Entra

Este comando debe ejecutarlo un administrador de Entra con **Privileged Role Administrator activo o permisos equivalentes**:

```powershell
.\scripts\grant-sql-directory-readers.ps1 `
  -SubscriptionId $sub `
  -ResourceGroup $rg
```

Solicita confirmacion para conceder Directory Readers a la identidad de SQL MI. Ser Owner de la suscripcion no concede ese permiso de directorio.

Si la organizacion usa permisos Graph minimos aprobados en lugar de Directory Readers, aplicalos mediante su procedimiento.

Despues vuelve a la sesion del operador que pertenece al grupo administrador SQL/AKS. Espera la propagacion de permisos antes del siguiente paso.

## 12. Publicar la aplicacion y cargar datos

Desde el equipo privado, con Docker Linux iniciado:

```powershell
Set-Location (Join-Path $HOME 'autos-aks')
.\.venv\Scripts\Activate.ps1
az account set --subscription $sub

if ($LASTEXITCODE -ne 0) {
    throw 'No se pudo seleccionar la suscripcion'
}

.\scripts\deploy-app.ps1 `
  -SubscriptionId $sub `
  -ResourceGroup $rg `
  -Python .\.venv\Scripts\python.exe
```

Acepta la confirmacion.

El script comprueba endpoints privados, ejecuta pruebas, construye la imagen Linux/amd64, la publica en ACR, crea esquema y datos SQL, configura el usuario Workload Identity y despliega la aplicacion por digest.

Tambien ejecuta dry-run Kubernetes, espera el rollout, comprueba SQL desde un pod y prueba el sitio por HTTP.

**No ejecutes seed manualmente.** La carga inicial contiene 18 productos: nueve autos disponibles, un auto vendido en garaje y ocho repuestos. Repetir el seed no repone inventario comprado.

Se conservan precios CAD y horario comercial Toronto aunque el alojamiento este en USA.

## 13. Abrir y verificar la aplicacion

```powershell
.\scripts\smoke.ps1 -BaseUrl $out.publicUrl.value
Start-Process $out.publicUrl.value
```

**Comprobacion:** aparece `HTTP OK` y el navegador abre el catalogo.

Prueba manualmente:

1. Ver y filtrar el catalogo.
2. Comprar un auto de prueba.
3. Encontrarlo en el garaje.
4. Programar y cancelar un mantenimiento.
5. Comprar un repuesto.

Las compras son simuladas y usan datos sinteticos. No introduzcas medios de pago reales.

El sitio usa HTTP y WAF Detection, que registra pero no bloquea. Identidad, ACR y administracion usan HTTPS; SQL usa TDS con TLS. No conviertas esos protocolos a HTTP.

## 14. Consultar el estado de AKS

El script de publicacion elimina su kubeconfig temporal. Para inspeccionar manualmente:

```powershell
az aks get-credentials `
  --subscription $sub `
  --resource-group $rg `
  --name $out.aksName.value

kubelogin convert-kubeconfig -l azurecli

kubectl get nodes -o wide
kubectl -n autos get pods,service,pdb
kubectl -n autos logs deployment/autos-web --tail=80
kubectl -n autos exec deployment/autos-web -- python verify_sql.py
```

**Comprobacion:** nodos `Ready`, tres replicas listas y pods `Running`. No se exige distribucion por zonas.

## 15. Si cerraste la terminal

No necesitas volver a desplegar. Recupera la sesion:

```powershell
Set-Location (Join-Path $HOME 'autos-aks')
.\.venv\Scripts\Activate.ps1

$env:PATH = "$(Join-Path $env:LOCALAPPDATA 'AutosTools');$env:PATH"

az login

$seleccion = Read-Host 'Nombre o ID de la misma suscripcion'
az account set --subscription $seleccion

if ($LASTEXITCODE -ne 0) {
    throw 'No se pudo seleccionar la suscripcion'
}

$sub = az account show --query id --output tsv
$rg = 'rg-autos-dev-wus3'

$out = az deployment group show `
  --subscription $sub `
  --resource-group $rg `
  --name autos-dev `
  --query properties.outputs `
  --output json | ConvertFrom-Json
```

Esto basta para consultar el entorno o repetir la publicacion. Si necesitas ejecutar nuevamente preflight o infraestructura, recupera tambien las variables del paso 5 y conserva el SKU que realmente supero la validacion.

## Errores frecuentes y correcciones incorporadas

| Error | Accion |
|---|---|
| `unrecognized arguments: --subscription` con `az ad` | No agregar ese parametro a comandos de directorio. El wrapper actualizado ya lo omite. |
| SKU ausente o `NotAvailableForSubscription` | Mantener West US 3, probar los dos SKUs alternativos y repetir preflight. |
| Restriccion solo de zonas | Usar `$zonas = @()`; no significa `@('1')`. Las restricciones regionales siguen aplicando. |
| SQL `Visible` | No equivale a habilitado para aprovisionar. Requiere soporte o region nuevamente comprobada. |
| Cuota MI insuficiente | Solicitar cuota especifica de SQL MI Standard Series; cuota VM o SQL Database no la reemplaza. |
| `PlanOnly requiere un resource group existente` | Crear primero el grupo con el paso 8. No quitar PlanOnly para saltar controles. |
| DNS publico o timeout privado | Corregir VPN, rutas y DNS del paso 10. No abrir servicios al publico. |
| Docker no conecta | Iniciar Docker Desktop y comprobar que responde `linux`. |
| `SubscriptionNotEnabledEncryptionAtHost` | Completar el paso 6.1, esperar Registered y actualizar Microsoft.Compute. Despues repetir preflight y PlanOnly. |
| `ConflictWithNetworkIntentPolicy` en NSG/rutas SQL | Usar el codigo corregido y seguir 8.1. No eliminar reglas/rutas administradas ni deshabilitar la delegacion. |
| Error al crear usuario SQL | Revisar grupo administrador, permisos de directorio de la identidad SQL MI y propagacion. |
| Gateway 502 despues de publicar | Revisar rollout, pods, logs, SQL y backend health del Gateway. Repetir smoke despues de corregir. |
| Variables vacias en otra terminal | Recuperar la sesion con el paso 15. |

## Referencias y alcance

- `DESPLIEGUE.md`: manual tecnico complementario.
- `VALIDACION.md`: evidencia y limites de las comprobaciones realizadas.
- `infra\deployment-options.json`: opciones actuales.
- `.artifacts\region-options.json`: reporte de consultas.

La preparacion anterior no creo AKS, SQL MI, ACR ni Gateway; solo registro Microsoft.Sql con autorizacion. Los comandos de esta guia si crean recursos cuando ejecutas el paso 9.

Detener AKS no elimina los cargos de SQL MI, Gateway, ACR, discos u otros recursos. El entorno es de desarrollo y no representa una configuracion productiva.
