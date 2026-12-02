[CmdletBinding()]
param(
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [string]$Location = 'westus3',
    [string[]]$NodeVmSizes = @(
        'Standard_D4s_v4', 'Standard_D4ds_v4', 'Standard_D4as_v4',
        'Standard_DC4ads_v5', 'Standard_D4s_v5', 'Standard_D4as_v5',
        'Standard_D4ds_v5', 'Standard_E4s_v5', 'Standard_F4s_v2',
        'Standard_D4s_v3', 'Standard_D2s_v3', 'Standard_D2as_v5'
    ),
    [string]$ReportPath
)
. "$PSScriptRoot\common.ps1"
$skus = @((Invoke-Az -Arguments @(
    'vm', 'list-skus', '-l', $Location, '--resource-type', 'virtualMachines', '--all', '-o', 'json'
)) | ConvertFrom-Json)
$usage = @((Invoke-Az -Arguments @('vm', 'list-usage', '-l', $Location, '-o', 'json')) | ConvertFrom-Json)
$profiles = @('', '1,2,3', '1,2', '1,3', '2,3', '1', '2', '3')
$results = @(foreach ($size in $NodeVmSizes) {
    $sku = $skus | Where-Object name -eq $size | Select-Object -First 1
    foreach ($profile in $profiles) {
        $zones = @(if ($profile) { $profile -split ',' })
        Get-NodeSkuAssessment -Sku $sku -NodeVmSize $size -Location $Location -Zones $zones -Usage $usage
    }
})
if ($ReportPath) {
    $report = [pscustomobject]@{
        CheckedAtUtc = [DateTime]::UtcNow.ToString('o')
        Location = $Location
        InventorySkuCount = $skus.Count
        Results = $results
        Scope = 'Consultas Compute SKU/cuota. No es validacion ARM ni aprovisionamiento ni reserva de capacidad.'
    }
    $report | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $ReportPath -Encoding utf8
}
$results | Sort-Object -Property @{ Expression = 'Allowed'; Descending = $true }, @{ Expression = 'ZoneCount'; Descending = $true }, VmSize, Zones
