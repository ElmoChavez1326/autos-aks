[CmdletBinding()]
param(
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [Parameter(Mandatory)][guid]$AdminGroupObjectId,
    [string]$Location = 'westus3',
    [string]$NodeVmSize = 'Standard_D4s_v4',
    [AllowEmptyCollection()][ValidateCount(0, 3)][ValidateSet('1', '2', '3')][string[]]$Zones = @(),
    [string]$KubernetesVersion
)
. "$PSScriptRoot\common.ps1"
foreach ($tool in @('az', 'python')) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "Falta $tool en PATH." }
}
$account = (Invoke-Az -Arguments @('account', 'show', '-o', 'json')) | ConvertFrom-Json
if ($account.state -ne 'Enabled') { throw 'Suscripcion no habilitada.' }
$hostEncryption = Invoke-Az -Arguments @(
    'feature', 'show', '--namespace', 'Microsoft.Compute', '--name', 'EncryptionAtHost',
    '--query', 'properties.state', '-o', 'tsv'
)
if ($hostEncryption.Trim() -ne 'Registered') {
    throw "EncryptionAtHost no habilitado (estado=$($hostEncryption.Trim())). Registrar Microsoft.Compute/EncryptionAtHost, esperar Registered y volver a registrar Microsoft.Compute. Ver PASO-A-PASO.md, paso 6.1."
}
$group = (Invoke-Az -Arguments @('ad', 'group', 'show', '--group', "$AdminGroupObjectId", '-o', 'json')) | ConvertFrom-Json
$versions = (Invoke-Az -Arguments @('aks', 'get-versions', '-l', $Location, '-o', 'json')) | ConvertFrom-Json
$ga = @($versions.values | Where-Object { -not $_.isPreview })
if (-not $KubernetesVersion) {
    $default = @($ga | Where-Object { $_.isDefault })
    $selected = if ($default.Count) { $default[0] } else { $ga | Sort-Object { [version]$_.version } -Descending | Select-Object -First 1 }
    $KubernetesVersion = $selected.patchVersions.PSObject.Properties.Name | Sort-Object { [version]$_ } -Descending | Select-Object -First 1
}
$allPatches = @($ga | ForEach-Object { $_.patchVersions.PSObject.Properties.Name })
if ($KubernetesVersion -notin $allPatches) { throw "Version $KubernetesVersion no aparece como GA en $Location." }
$skus = @((Invoke-Az -Arguments @(
    'vm', 'list-skus', '-l', $Location, '--resource-type', 'virtualMachines',
    '--size', $NodeVmSize, '--all', '-o', 'json'
)) | ConvertFrom-Json)
$sku = $skus | Where-Object name -eq $NodeVmSize | Select-Object -First 1
$usage = (Invoke-Az -Arguments @('vm', 'list-usage', '-l', $Location, '-o', 'json')) | ConvertFrom-Json
$assessment = Get-NodeSkuAssessment -Sku $sku -NodeVmSize $NodeVmSize -Location $Location -Zones $Zones -Usage $usage
if (-not $assessment.Allowed) { throw $assessment.Reasons }
$sqlProvider = (Invoke-Az -Arguments @('provider', 'show', '-n', 'Microsoft.Sql', '--query', 'registrationState', '-o', 'tsv'))
if ($sqlProvider.Trim() -ne 'Registered') { throw 'Microsoft.Sql no registrado. Registrar el proveedor explicitamente antes de consultar capacidad SQL.' }
$caps = (Invoke-Az -Arguments @(
    'rest', '--method', 'get', '--url',
    "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.Sql/locations/$Location/capabilities?api-version=2023-08-01",
    '-o', 'json'
)) | ConvertFrom-Json
$sqlUsage = (Invoke-Az -Arguments @(
    'rest', '--method', 'get', '--url',
    "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.Sql/locations/$Location/usages?api-version=2023-08-01",
    '-o', 'json'
)) | ConvertFrom-Json
$sqlAssessment = Get-SqlMiAssessment -Capabilities $caps -Usage $sqlUsage
if (-not $sqlAssessment.Allowed) { throw $sqlAssessment.Reasons }
Invoke-Az -Arguments @('bicep', 'build', '--file', "$ProjectRoot\infra\main.bicep", '--outfile', "$ProjectRoot\infra\main.json") | Out-Null
Write-Warning 'La capacidad fisica, permisos RBAC, Azure Policy y concesiones de Graph requieren validacion antes del despliegue. Las consultas de cuota no reservan capacidad.'
[pscustomobject]@{
    Location = $Location
    KubernetesVersion = $KubernetesVersion
    AdminGroupName = $group.displayName
    VmSize = $NodeVmSize
    Zones = $Zones
    AvailableZones = $assessment.AvailableZones
    RequiredVcpuHeadroom = $assessment.RequiredVcpuHeadroom
    SqlMiFreeVcores = $sqlAssessment.FreeVcores
}
