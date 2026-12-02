Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path $PSScriptRoot -Parent

function Invoke-Checked {
    param([string]$File, [string[]]$Arguments)
    & $File @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$File fallo (exit $LASTEXITCODE)." }
}

function Invoke-Az {
    param([string[]]$Arguments)
    $scopedArguments = $Arguments
    if ($Arguments[0] -ne 'ad') {
        $scopedArguments += @('--subscription', $SubscriptionId)
    }
    Invoke-Checked -File az -Arguments ($scopedArguments + @('--only-show-errors'))
}

function Get-Outputs {
    param([string]$ResourceGroup, [string]$DeploymentName = 'autos-dev')
    $json = Invoke-Az -Arguments @(
        'deployment', 'group', 'show', '-g', $ResourceGroup, '-n', $DeploymentName,
        '--query', 'properties.outputs', '-o', 'json'
    )
    return ($json | ConvertFrom-Json)
}

function Get-NodeSkuAssessment {
    param(
        [AllowNull()][object]$Sku,
        [string]$NodeVmSize,
        [string]$Location,
        [AllowEmptyCollection()][ValidateCount(0, 3)][ValidateSet('1', '2', '3')][string[]]$Zones = @(),
        [object[]]$Usage
    )
    $reasons = [Collections.Generic.List[string]]::new()
    if (@($Zones | Select-Object -Unique).Count -ne $Zones.Count) {
        $reasons.Add('Las zonas no pueden repetirse.')
    }
    $availableZones = @()
    $headroom = 0
    if (-not $Sku) {
        $reasons.Add("El SKU $NodeVmSize no aparece en $Location para esta suscripcion.")
    } else {
        $availableZones = @($Sku.locationInfo | Where-Object { $_.location -eq $Location } | ForEach-Object {
            if ($_.PSObject.Properties['zones']) { $_.zones }
        })
        foreach ($zone in $Zones) {
            if ($zone -notin $availableZones) { $reasons.Add("SKU $NodeVmSize no disponible en zona $zone.") }
        }
        foreach ($restriction in @($Sku.restrictions)) {
            $info = $restriction.PSObject.Properties['restrictionInfo']
            $locations = @(if ($info -and $info.Value.PSObject.Properties['locations']) {
                $info.Value.locations
            } else { $restriction.values })
            if ($locations.Count -gt 0 -and $Location -notin $locations) { continue }
            $applies = $restriction.type -ne 'Zone'
            if ($restriction.type -eq 'Zone') {
                $blockedZones = if ($info -and $info.Value.PSObject.Properties['zones']) {
                    @($info.Value.zones)
                } else { $Zones }
                $applies = @($Zones | Where-Object { $_ -in $blockedZones }).Count -gt 0
            }
            if ($applies) {
                $details = ConvertTo-Json -InputObject $restriction -Depth 8 -Compress
                $reasons.Add("SKU $NodeVmSize restringido en $Location. Restricciones Azure: $details.")
            }
        }
        $capabilities = @{}
        foreach ($capability in $Sku.capabilities) { $capabilities[$capability.name] = $capability.value }
        $vcpus = [int]$capabilities['vCPUs']
        if ($vcpus -lt 2 -or [double]$capabilities['MemoryGB'] -lt 4) {
            $reasons.Add('El pool System requiere al menos 2 vCPU y 4 GiB por nodo.')
        }
        if ($NodeVmSize -like 'Standard_B*' -or $capabilities['CpuArchitectureType'] -ne 'x64' -or
            $capabilities['HyperVGenerations'] -notmatch '(^|,)V2(,|$)') {
            $reasons.Add('Se requiere un SKU no burstable, x64 y Gen2 para AzureLinux.')
        }
        if ($capabilities['EncryptionAtHostSupported'] -ne 'True') {
            $reasons.Add('El SKU no confirma soporte de cifrado en host requerido por la plantilla.')
        }
        $poolCount = [Math]::Max(1, $Zones.Count)
        $headroom = $vcpus * 3 * $poolCount
        $family = $Usage | Where-Object { $_.name.value -eq $Sku.family } | Select-Object -First 1
        $regional = $Usage | Where-Object { $_.name.value -eq 'cores' } | Select-Object -First 1
        foreach ($limit in @($family, $regional)) {
            if (-not $limit -or ([int]$limit.limit - [int]$limit.currentValue) -lt $headroom) {
                $reasons.Add("Se necesitan al menos $headroom vCPU libres en familia y region para $poolCount pools, maximo 2 nodos y 1 surge por pool.")
            }
        }
    }
    [pscustomobject]@{
        VmSize = $NodeVmSize
        Location = $Location
        Zones = $Zones -join ','
        ZoneCount = $Zones.Count
        AvailableZones = $availableZones -join ','
        RequiredVcpuHeadroom = $headroom
        Allowed = $reasons.Count -eq 0
        Reasons = $reasons -join ' '
    }
}

function Get-SqlMiAssessment {
    param([object]$Capabilities, [object]$Usage)
    $reasons = [Collections.Generic.List[string]]::new()
    $available = @('Available', 'Default')
    if ($Capabilities.status -notin $available) {
        $detail = if ($Capabilities.PSObject.Properties['reason']) { $Capabilities.reason } else { '' }
        $reasons.Add("SQL regional no habilitado: status=$($Capabilities.status). $detail")
    }
    $configurationFound = $false
    foreach ($version in $Capabilities.supportedManagedInstanceVersions) {
        if ($version.status -notin $available) { continue }
        foreach ($edition in $version.supportedEditions) {
            if ($edition.name -ne 'GeneralPurpose' -or $edition.status -notin $available -or $edition.isGeneralPurposeV2) { continue }
            foreach ($family in $edition.supportedFamilies) {
                if ($family.sku -ne 'GP_Gen5' -or $family.status -notin $available) { continue }
                $license = @($family.supportedLicenseTypes | Where-Object { $_.name -eq 'LicenseIncluded' -and $_.status -in $available })
                foreach ($cores in $family.supportedVcoresValues) {
                    if ($cores.value -ne 4 -or -not $cores.standaloneSupported -or $cores.status -notin $available -or $license.Count -eq 0) { continue }
                    $units = @{ Megabytes = 1.0 / 1024; Gigabytes = 1.0; Terabytes = 1024.0 }
                    foreach ($storage in $cores.supportedStorageSizes) {
                        if ($storage.status -notin $available -or -not $units.ContainsKey($storage.minValue.unit) -or
                            -not $units.ContainsKey($storage.maxValue.unit) -or -not $units.ContainsKey($storage.scaleSize.unit)) { continue }
                        $min = [double]$storage.minValue.limit * $units[$storage.minValue.unit]
                        $max = [double]$storage.maxValue.limit * $units[$storage.maxValue.unit]
                        $step = [double]$storage.scaleSize.limit * $units[$storage.scaleSize.unit]
                        if ($min -le 32 -and $max -ge 32 -and $step -gt 0 -and (32 - $min) % $step -eq 0) { $configurationFound = $true }
                    }
                }
            }
        }
    }
    if (-not $configurationFound) { $reasons.Add('No se confirma SQL MI GP_Gen5 standalone, LicenseIncluded, 4 vCores y 32 GB.') }
    $quota = $Usage.value | Where-Object name -eq 'SubscriptionSQLManagedInstanceStandardSeriesVCoreQuota' | Select-Object -First 1
    $free = if ($quota) { [double]$quota.properties.limit - [double]$quota.properties.currentValue } else { 0 }
    if (-not $quota -or $free -lt 4) {
        $reasons.Add("SQL MI Standard Series requiere 4 vCores libres; disponibles: $free. Solicitar cuota MI, no cuota de VM ni SQL Database.")
    }
    [pscustomobject]@{
        Allowed = $reasons.Count -eq 0
        Status = $Capabilities.status
        FreeVcores = $free
        Reasons = $reasons -join ' '
    }
}

function Get-AppManifest {
    param(
        [string]$Image,
        [string]$ClientId,
        [string]$SqlServer,
        [string]$Location,
        [AllowEmptyCollection()][ValidateCount(0, 3)][ValidateSet('1', '2', '3')][string[]]$Zones = @()
    )
    $labels = @($Zones | ForEach-Object { "$Location-$_" })
    $affinity = ''
    $spread = ''
    if ($Zones.Count -gt 0) {
        $affinity = @"
      affinity:
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
              - matchExpressions:
                  - key: topology.kubernetes.io/zone
                    operator: In
                    values: $(ConvertTo-Json -InputObject $labels -Compress)
"@
        $spread = @"
        - maxSkew: 1
          minDomains: $($Zones.Count)
          topologyKey: topology.kubernetes.io/zone
          whenUnsatisfiable: DoNotSchedule
          labelSelector:
            matchLabels:
              app: autos-web
"@
    }
    [IO.File]::ReadAllText("$ProjectRoot\k8s\app.yaml").
        Replace('${IMAGE}', $Image).
        Replace('${APP_CLIENT_ID}', $ClientId).
        Replace('${SQL_SERVER}', $SqlServer).
        Replace('${ZONE_AFFINITY}', $affinity).
        Replace('${ZONE_SPREAD}', $spread)
}

function Assert-AppZonePlacement {
    param([AllowEmptyCollection()][string[]]$ExpectedZoneLabels, [object]$Pods, [object]$Nodes)
    if ($ExpectedZoneLabels.Count -eq 0) {
        if (@($Pods.items | Where-Object { $_.status.phase -eq 'Running' }).Count -eq 0) { throw 'No hay pods Running en modo regional.' }
        return
    }
    $podZones = @($Pods.items | Where-Object { $_.status.phase -eq 'Running' } | ForEach-Object {
        $nodeName = $_.spec.nodeName
        $node = $Nodes.items | Where-Object { $_.metadata.name -eq $nodeName } | Select-Object -First 1
        if (-not $node) { throw "No se encontro el nodo $nodeName de un pod Running." }
        $node.metadata.labels.'topology.kubernetes.io/zone'
    } | Sort-Object -Unique)
    if ($podZones.Count -eq 0 -or
        @(Compare-Object -ReferenceObject $ExpectedZoneLabels -DifferenceObject $podZones).Count -gt 0) {
        throw "Las zonas de los pods ($($podZones -join ',')) no coinciden con las seleccionadas ($($ExpectedZoneLabels -join ','))."
    }
}

function Assert-PrivateEndpoint {
    param([string]$HostName, [int]$Port)
    $addresses = [Net.Dns]::GetHostAddresses($HostName)
    $private = @($addresses | Where-Object {
        $b = $_.GetAddressBytes()
        $b.Length -eq 4 -and ($b[0] -eq 10 -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and $b[1] -eq 168))
    })
    if ($private.Count -eq 0) { throw "$HostName no resuelve a IP privada. Revisar DNS y conexion a VNet." }
    $client = [Net.Sockets.TcpClient]::new()
    try {
        $connect = $client.ConnectAsync($HostName, $Port)
        if (-not $connect.Wait(10000)) { throw "Timeout hacia $HostName`:$Port" }
        $connect.GetAwaiter().GetResult()
    } finally { $client.Dispose() }
}
