[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [string]$ResourceGroup = 'rg-autos-dev'
)
. "$PSScriptRoot\common.ps1"
$outputs = Get-Outputs -ResourceGroup $ResourceGroup
$principalId = $outputs.sqlIdentityObjectId.value
$templateId = '88d8e3e3-c189-46e8-94e1-9cb291a999b3'
$roles = (Invoke-Az -Arguments @(
    'rest', '--method', 'get', '--url',
    "https://graph.microsoft.com/v1.0/directoryRoles?`$filter=roleTemplateId eq '$templateId'",
    '-o', 'json'
)) | ConvertFrom-Json
$role = @($roles.value) | Select-Object -First 1
if ($role) {
    $next = "https://graph.microsoft.com/v1.0/directoryRoles/$($role.id)/members?`$select=id"
    while ($next) {
        $members = (Invoke-Az -Arguments @('rest', '--method', 'get', '--url', $next, '-o', 'json')) | ConvertFrom-Json
        if (@($members.value | Where-Object { $_.id -eq $principalId }).Count -gt 0) {
            Write-Output 'Directory Readers ya asignado.'
            return
        }
        $nextProperty = $members.PSObject.Properties['@odata.nextLink']
        $next = if ($nextProperty) { $nextProperty.Value } else { $null }
    }
}
if (-not $PSCmdlet.ShouldProcess(
    "Identidad de SQL MI $principalId",
    'Conceder rol de tenant Directory Readers. Requiere Privileged Role Administrator; no es un rol Azure RBAC'
)) { return }
if (-not $role) {
    $json = @{roleTemplateId = $templateId} | ConvertTo-Json -Compress
    $temp = [IO.Path]::GetTempFileName()
    try {
        [IO.File]::WriteAllText($temp, $json)
        $role = (Invoke-Az -Arguments @(
            'rest', '--method', 'post', '--url', 'https://graph.microsoft.com/v1.0/directoryRoles',
            '--headers', 'Content-Type=application/json', '--body', "@$temp", '-o', 'json'
        )) | ConvertFrom-Json
    } finally { Remove-Item -LiteralPath $temp }
}
$temp = [IO.Path]::GetTempFileName()
try {
    [IO.File]::WriteAllText($temp, (@{
        '@odata.id' = "https://graph.microsoft.com/v1.0/directoryObjects/$principalId"
    } | ConvertTo-Json -Compress))
    Invoke-Az -Arguments @(
        'rest', '--method', 'post', '--url',
        "https://graph.microsoft.com/v1.0/directoryRoles/$($role.id)/members/`$ref",
        '--headers', 'Content-Type=application/json', '--body', "@$temp"
    )
} finally { Remove-Item -LiteralPath $temp }
