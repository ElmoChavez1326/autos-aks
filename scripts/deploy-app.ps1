[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [string]$ResourceGroup = 'rg-autos-dev',
    [string]$Python = 'python'
)
. "$PSScriptRoot\common.ps1"
foreach ($tool in @('docker', 'kubectl', 'kubelogin', $Python)) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "Falta $tool. Ejecutar desde runner privado con Docker Linux." }
}
$o = Get-Outputs -ResourceGroup $ResourceGroup
$expectedZones = @($o.availabilityZones.value)
if ($expectedZones.Count -gt 3) { throw 'availabilityZones debe estar vacio (regional) o contener hasta 3 zonas.' }
Assert-PrivateEndpoint -HostName $o.acrLoginServer.value -Port 443
Assert-PrivateEndpoint -HostName $o.sqlServer.value -Port 1433
if (-not $PSCmdlet.ShouldProcess(
    $ResourceGroup, 'Construir/publicar imagen, cargar schema/datos sinteticos y desplegar tres replicas en AKS'
)) { return }
Invoke-Checked -File $Python -Arguments @('-m', 'unittest', 'discover', '-s', "$ProjectRoot\app\tests", '-v')
Invoke-Az -Arguments @('acr', 'login', '-n', $o.acrName.value) | Out-Null
$tag = (Get-Date -AsUTC -Format 'yyyyMMddHHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$imageTag = "$($o.acrLoginServer.value)/autos-web:$tag"
Invoke-Checked -File docker -Arguments @('build', '--platform', 'linux/amd64', '--pull', '-t', $imageTag, "$ProjectRoot\app")
Invoke-Checked -File docker -Arguments @('push', $imageTag)
$inspection = (Invoke-Checked -File docker -Arguments @('image', 'inspect', $imageTag, '--format', '{{json .RepoDigests}}')) | ConvertFrom-Json
$image = @($inspection | Where-Object { $_ -like "$($o.acrLoginServer.value)/autos-web@sha256:*" }) | Select-Object -First 1
if (-not $image) { throw 'No fue posible obtener digest inmutable de la imagen publicada.' }
$env:SQL_SERVER = $o.sqlServer.value
$env:SQL_DATABASE = 'autos'
$env:APP_IDENTITY_NAME = $o.appIdentityName.value
$env:APP_IDENTITY_OBJECT_ID = $o.appIdentityObjectId.value
Invoke-Checked -File $Python -Arguments @("$ProjectRoot\app\bootstrap.py")

$tempDir = Join-Path ([IO.Path]::GetTempPath()) ('autos-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempDir | Out-Null
$previousKubeconfig = $env:KUBECONFIG
try {
    $env:KUBECONFIG = Join-Path $tempDir 'kubeconfig'
    Invoke-Az -Arguments @('aks', 'get-credentials', '-g', $ResourceGroup, '-n', $o.aksName.value, '--file', $env:KUBECONFIG) | Out-Null
    Invoke-Checked -File kubelogin -Arguments @('convert-kubeconfig', '-l', 'azurecli')
    $rawConfig = (Invoke-Checked -File kubectl -Arguments @('config', 'view', '--minify', '-o', 'json')) | ConvertFrom-Json
    $apiHost = ([uri]$rawConfig.clusters[0].cluster.server).Host
    Assert-PrivateEndpoint -HostName $apiHost -Port 443
    $manifest = Get-AppManifest -Image $image -ClientId $o.appIdentityClientId.value -SqlServer $o.sqlServer.value -Location $o.location.value -Zones $expectedZones
    $manifestPath = Join-Path $tempDir 'app.yaml'
    [IO.File]::WriteAllText($manifestPath, $manifest)
    $namespacePath = Join-Path $tempDir 'namespace.yaml'
    [IO.File]::WriteAllText($namespacePath, ($manifest -split '(?m)^---', 2)[0])
    Invoke-Checked -File kubectl -Arguments @('apply', '-f', $namespacePath)
    Invoke-Checked -File kubectl -Arguments @('apply', '--dry-run=server', '-f', $manifestPath)
    Invoke-Checked -File kubectl -Arguments @('apply', '-f', $manifestPath)
    Invoke-Checked -File kubectl -Arguments @('-n', 'autos', 'rollout', 'status', 'deployment/autos-web', '--timeout=900s')
    Invoke-Checked -File kubectl -Arguments @('-n', 'autos', 'get', 'pods', '-o', 'wide')
    Invoke-Checked -File kubectl -Arguments @('-n', 'autos', 'exec', 'deployment/autos-web', '--', 'python', 'verify_sql.py')
    $pods = (Invoke-Checked -File kubectl -Arguments @('-n', 'autos', 'get', 'pods', '-l', 'app=autos-web', '-o', 'json')) | ConvertFrom-Json
    $nodes = (Invoke-Checked -File kubectl -Arguments @('get', 'nodes', '-o', 'json')) | ConvertFrom-Json
    $expectedLabels = @($expectedZones | ForEach-Object { "$($o.location.value)-$_" })
    Assert-AppZonePlacement -ExpectedZoneLabels $expectedLabels -Pods $pods -Nodes $nodes
    & "$PSScriptRoot\smoke.ps1" -BaseUrl $o.publicUrl.value
} finally {
    $env:KUBECONFIG = $previousKubeconfig
    foreach ($file in @('kubeconfig', 'app.yaml', 'namespace.yaml')) {
        $path = Join-Path $tempDir $file
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
    }
    Remove-Item -LiteralPath $tempDir
}
