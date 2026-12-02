[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [Parameter(Mandatory)][guid]$AdminGroupObjectId,
    [string]$ResourceGroup = 'rg-autos-dev',
    [string]$Location = 'westus3',
    [string]$BootstrapCidr = '10.70.19.0/24',
    [string]$KubernetesVersion,
    [string]$NodeVmSize = 'Standard_D4s_v4',
    [AllowEmptyCollection()][ValidateCount(0, 3)][ValidateSet('1', '2', '3')][string[]]$Zones = @(),
    [switch]$PlanOnly
)
. "$PSScriptRoot\common.ps1"
$preflight = & "$PSScriptRoot\preflight.ps1" -SubscriptionId $SubscriptionId -AdminGroupObjectId $AdminGroupObjectId -Location $Location -KubernetesVersion $KubernetesVersion -NodeVmSize $NodeVmSize -Zones $Zones
$exists = Invoke-Az -Arguments @('group', 'exists', '-n', $ResourceGroup, '-o', 'tsv')
if ($PlanOnly -and $exists.Trim() -ne 'true') {
    throw 'PlanOnly requiere un resource group existente; no se creara ninguno.'
}
$sqlNetwork = @(if ($exists.Trim() -eq 'true') {
    (Invoke-Az -Arguments @(
        'resource', 'list', '-g', $ResourceGroup,
        '--query', "[?type=='Microsoft.Network/networkSecurityGroups' || type=='Microsoft.Network/routeTables'].{name:name,type:type}",
        '-o', 'json'
    )) | ConvertFrom-Json
})
$reuseSqlNsg = @($sqlNetwork | Where-Object { $_.type -eq 'Microsoft.Network/networkSecurityGroups' -and $_.name -eq 'nsg-autos-dev-sqlmi' }).Count -gt 0
$reuseSqlRoutes = @($sqlNetwork | Where-Object { $_.type -eq 'Microsoft.Network/routeTables' -and $_.name -eq 'rt-autos-dev-sqlmi' }).Count -gt 0
Write-Verbose "Reutilizar NSG SQL: $reuseSqlNsg; tabla de rutas SQL: $reuseSqlRoutes"
# Azure CLI acepta arrays con comillas simples; evita que az.cmd pierda las comillas JSON en Windows.
$zonesJson = (ConvertTo-Json -InputObject @($preflight.Zones) -Compress).Replace('"', "'")
$parameters = @(
    "location=$Location",
    "adminGroupObjectId=$AdminGroupObjectId",
    "adminGroupName=$($preflight.AdminGroupName)",
    "kubernetesVersion=$($preflight.KubernetesVersion)",
    "nodeVmSize=$($preflight.VmSize)",
    "availabilityZones=$zonesJson",
    "bootstrapCidr=$BootstrapCidr",
    "reuseSqlNsg=$($reuseSqlNsg.ToString().ToLowerInvariant())",
    "reuseSqlRoutes=$($reuseSqlRoutes.ToString().ToLowerInvariant())"
)
$deployment = @('deployment', 'group')
$argsBase = @('-g', $ResourceGroup, '--template-file', "$ProjectRoot\infra\main.bicep", '--parameters') + $parameters
if ($PlanOnly) {
    Invoke-Az -Arguments ($deployment + @('validate') + $argsBase)
    Invoke-Az -Arguments ($deployment + @('what-if') + $argsBase)
    return
}
if (-not $PSCmdlet.ShouldProcess(
    "$SubscriptionId / $ResourceGroup",
    'Crear recursos facturables: AKS privado, SQL MI, ACR Premium y Application Gateway. HTTP y Detection son solo para demo'
)) { return }
Invoke-Az -Arguments @('group', 'create', '-n', $ResourceGroup, '-l', $Location, '--tags', 'environment=development', 'workload=autos') | Out-Null
Invoke-Az -Arguments ($deployment + @('validate') + $argsBase) | Out-Null
Invoke-Az -Arguments ($deployment + @('what-if') + $argsBase)
Invoke-Az -Arguments ($deployment + @('create', '-n', 'autos-dev', '--mode', 'Incremental') + $argsBase) | Out-Null
Get-Outputs -ResourceGroup $ResourceGroup
