[CmdletBinding()]
param(
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [string[]]$Locations = @(
        'eastus', 'eastus2', 'centralus', 'northcentralus', 'southcentralus',
        'westus', 'westus2', 'westus3', 'westcentralus', 'canadacentral', 'canadaeast'
    ),
    [ValidatePattern('^Standard_[A-Za-z0-9_]+$')][string[]]$NodeVmSizes = @(
        'Standard_D4s_v4', 'Standard_D4ds_v4', 'Standard_D4as_v4',
        'Standard_D4as_v5', 'Standard_D4s_v5', 'Standard_D4as_v6', 'Standard_D4s_v6'
    ),
    [string]$SkuInventoryPath,
    [string]$ReportPath
)
. "$PSScriptRoot\common.ps1"
$sqlProvider = Invoke-Az -Arguments @('provider', 'show', '-n', 'Microsoft.Sql', '--query', 'registrationState', '-o', 'tsv')
if ($sqlProvider.Trim() -ne 'Registered') { throw 'Registrar Microsoft.Sql explicitamente antes de comparar capacidades y cuotas MI.' }
if ($SkuInventoryPath) {
    $skus = @(Get-Content -LiteralPath $SkuInventoryPath -Raw | ConvertFrom-Json)
    $skuSource = "Snapshot: $((Get-Item -LiteralPath $SkuInventoryPath).LastWriteTimeUtc.ToString('o'))"
} else {
    $query = '[?' + (($NodeVmSizes | ForEach-Object { "name=='$_'" }) -join ' || ') + ']'
    $skus = @((Invoke-Az -Arguments @('vm', 'list-skus', '--resource-type', 'virtualMachines', '--all', '--query', $query, '-o', 'json')) | ConvertFrom-Json)
    $skuSource = 'Consulta Compute en vivo'
}
$catalog = @{}
foreach ($provider in @('Microsoft.Network', 'Microsoft.ContainerRegistry', 'Microsoft.OperationalInsights', 'Microsoft.ContainerService')) {
    $catalog[$provider] = (Invoke-Az -Arguments @('provider', 'show', '-n', $provider, '-o', 'json')) | ConvertFrom-Json
}
$requirements = @{
    'Microsoft.Network' = @('applicationGateways', 'publicIPAddresses')
    'Microsoft.ContainerRegistry' = @('registries')
    'Microsoft.OperationalInsights' = @('workspaces')
    'Microsoft.ContainerService' = @('managedClusters')
}
$regionCatalog = ((Invoke-Az -Arguments @(
    'rest', '--method', 'get', '--url',
    "https://management.azure.com/subscriptions/$SubscriptionId/locations?api-version=2022-12-01",
    '-o', 'json'
)) | ConvertFrom-Json).value
$results = @(foreach ($location in $Locations) {
    $reasons = [Collections.Generic.List[string]]::new()
    $displayName = $null
    try {
        $regionInfo = $regionCatalog | Where-Object name -eq $location | Select-Object -First 1
        if (-not $regionInfo) { throw 'Region no publicada para la suscripcion.' }
        $displayName = $regionInfo.displayName
        if ($regionInfo.metadata.geography -notin @('United States', 'Canada') -or $regionInfo.metadata.regionType -ne 'Physical') {
            throw 'Solo se admiten regiones fisicas comerciales de USA y Canada.'
        }
        foreach ($provider in $requirements.Keys) {
            foreach ($type in $requirements[$provider]) {
                $resourceType = $catalog[$provider].resourceTypes | Where-Object resourceType -eq $type | Select-Object -First 1
                if (-not $resourceType -or $displayName -notin $resourceType.locations) { $reasons.Add("$provider/$type no publica soporte regional.") }
            }
        }
        $usage = @((Invoke-Az -Arguments @('vm', 'list-usage', '-l', $location, '-o', 'json')) | ConvertFrom-Json)
        $versions = (Invoke-Az -Arguments @('aks', 'get-versions', '-l', $location, '-o', 'json')) | ConvertFrom-Json
        $ga = @($versions.values | Where-Object { -not $_.isPreview })
        if ($ga.Count -eq 0) { $reasons.Add('No se encontraron versiones AKS GA.') }
        $caps = (Invoke-Az -Arguments @(
            'rest', '--method', 'get', '--url',
            "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.Sql/locations/$location/capabilities?api-version=2023-08-01",
            '-o', 'json'
        )) | ConvertFrom-Json
        $sqlUsage = (Invoke-Az -Arguments @(
            'rest', '--method', 'get', '--url',
            "https://management.azure.com/subscriptions/$SubscriptionId/providers/Microsoft.Sql/locations/$location/usages?api-version=2023-08-01",
            '-o', 'json'
        )) | ConvertFrom-Json
        $sql = Get-SqlMiAssessment -Capabilities $caps -Usage $sqlUsage
        if (-not $sql.Allowed) { $reasons.Add($sql.Reasons) }
        foreach ($size in $NodeVmSizes) {
            $sku = $skus | Where-Object { $_.name -eq $size -and $location -in $_.locations } | Select-Object -First 1
            $node = Get-NodeSkuAssessment -Sku $sku -NodeVmSize $size -Location $location -Zones @() -Usage $usage
            [pscustomobject]@{
                Location = $location
                VmSize = $size
                Zones = @()
                ComputeAllowed = $node.Allowed
                RequiredVcpuHeadroom = $node.RequiredVcpuHeadroom
                SqlStatus = $sql.Status
                SqlMiFreeVcores = $sql.FreeVcores
                Allowed = $node.Allowed -and $reasons.Count -eq 0
                Reasons = (@($node.Reasons) + @($reasons)) -join ' '
            }
        }
    } catch {
        [pscustomobject]@{
            Location = $location; VmSize = ''; Zones = @(); ComputeAllowed = $false
            RequiredVcpuHeadroom = 0; SqlStatus = 'Unverified'; SqlMiFreeVcores = 0
            Allowed = $false; Reasons = $_.Exception.Message
        }
    }
})
if ($ReportPath) {
    [pscustomobject]@{
        CheckedAtUtc = [DateTime]::UtcNow.ToString('o')
        SkuSource = $skuSource
        Scope = 'SKU, cuota Compute, AKS GA, catalogo de servicios y SQL MI GP_Gen5 4/32 con cuota. No es ARM validate ni reserva de capacidad.'
        Results = $results
    } | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $ReportPath -Encoding utf8
}
$results | Sort-Object -Property @{ Expression = 'Allowed'; Descending = $true }, Location, VmSize
