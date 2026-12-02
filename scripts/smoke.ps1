[CmdletBinding()]
param([Parameter(Mandatory)][uri]$BaseUrl)
$ErrorActionPreference = 'Stop'
if ($BaseUrl.Scheme -ne 'http') { throw 'Esta demo debe probarse con HTTP.' }
$url = $BaseUrl.AbsoluteUri.TrimEnd('/')
$ready = $false
for ($attempt = 0; $attempt -lt 40; $attempt++) {
    try {
        $response = Invoke-RestMethod "$url/health/ready" -TimeoutSec 10
        if ($response.status -eq 'ready') { $ready = $true; break }
    } catch { Start-Sleep -Seconds 15 }
}
if (-not $ready) { throw 'Gateway/backend no disponible en tiempo esperado.' }
foreach ($path in @('/', '/static/app.js', '/static/style.css')) {
    if ((Invoke-WebRequest "$url$path" -TimeoutSec 20).StatusCode -ne 200) { throw "$path no responde." }
}
$catalog = Invoke-RestMethod "$url/api/catalog"
$parts = Invoke-RestMethod "$url/api/catalog?kind=part"
$garage = Invoke-RestMethod "$url/api/garage"
if (@($garage).Count -eq 0) { throw 'No hay vehiculo vendido de ejemplo; revisar seed.' }
Write-Output "HTTP OK. Autos disponibles: $(@($catalog).Count); partes: $(@($parts).Count); garaje: $(@($garage).Count)."
Write-Output 'Smoke no destructivo. Compras/citas se prueban en unittest y en navegador sobre BD local aislada.'
