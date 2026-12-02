[CmdletBinding()]
param([string]$Python = "$PSScriptRoot\..\.venv\Scripts\python.exe", [switch]$Browser)
. "$PSScriptRoot\common.ps1"
Invoke-Checked -File az -Arguments @('bicep', 'build', '--file', "$ProjectRoot\infra\main.bicep", '--outfile', "$ProjectRoot\infra\main.json")
$parseErrorsFound = @()
Get-ChildItem "$PSScriptRoot\*.ps1" | ForEach-Object {
    $tokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$parseErrors) | Out-Null
    $parseErrorsFound += $parseErrors
}
if ($parseErrorsFound.Count) { throw ($parseErrorsFound | Out-String) }
Write-Output 'PowerShell syntax: PASS'
$previous = $env:RUN_BROWSER_TESTS
try {
    $env:RUN_BROWSER_TESTS = if ($Browser) { '1' } else { '0' }
    Invoke-Checked -File $Python -Arguments @('-m', 'unittest', 'discover', '-s', "$ProjectRoot\app\tests", '-v')
} finally { $env:RUN_BROWSER_TESTS = $previous }
Invoke-Checked -File $Python -Arguments @('-m', 'pip', 'check')
Invoke-Checked -File $Python -Arguments @("$PSScriptRoot\validate-manifests.py")
$checkovPath = Join-Path (Split-Path (Get-Command $Python).Source) 'checkov'
if (-not (Test-Path -LiteralPath $checkovPath)) {
    throw 'Falta Checkov en el entorno Python. Instalar app\requirements-dev.txt.'
}
$env:CKV_DISABLE_VERSION_CHECK = '1'
Invoke-Checked -File $Python -Arguments @(
    $checkovPath, '-d', "$ProjectRoot\infra", '--config-file', "$ProjectRoot\.checkov.yml", '--compact'
)
Write-Output 'Validacion local completa. No se construyo imagen Docker ni se accedio a un AKS/SQL MI desplegados.'
