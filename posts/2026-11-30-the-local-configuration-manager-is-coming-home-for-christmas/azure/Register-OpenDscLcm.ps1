<#
.SYNOPSIS
    Points the OpenDSC LCM on this node at a pull server and registers it.

.DESCRIPTION
    Intended to run through Azure Run Command (RunPowerShellScript). Writes
    the LCM appsettings.json for pull mode, restarts the service so it
    registers immediately, and prints the node ID the server returned.
#>
param(
    [Parameter(Mandatory)]
    [string]$ServerUrl,

    [Parameter(Mandatory)]
    [string]$RegistrationKey,

    [ValidateSet('Monitor', 'Remediate')]
    [string]$ConfigurationMode = 'Monitor',

    [string]$ConfigurationModeInterval = '00:15:00'
)

$ErrorActionPreference = 'Stop'

$configDir = Join-Path $env:ProgramData 'OpenDSC\LCM'
$configPath = Join-Path $configDir 'appsettings.json'
New-Item -ItemType Directory -Path $configDir -Force | Out-Null

# The service runs as SYSTEM, so point it at dsc.exe explicitly instead of
# relying on the PATH of whoever ran the installer
$dscExe = Get-ChildItem -Path 'C:\Program Files\DSC' -Filter dsc.exe -Recurse | Select-Object -First 1
if (-not $dscExe) { throw 'dsc.exe was not found. Run Install-OpenDscLcm.ps1 first.' }

$settings = [ordered]@{
    LCM = [ordered]@{
        ConfigurationMode         = $ConfigurationMode
        ConfigurationSource       = 'Pull'
        ConfigurationModeInterval = $ConfigurationModeInterval
        DscExecutablePath         = $dscExe.FullName
        PullServer                = [ordered]@{
            ServerUrl         = $ServerUrl.TrimEnd('/')
            RegistrationKey   = $RegistrationKey
            CertificateSource = 'Managed'
            ReportCompliance  = $true
        }
    }
}

$settings | ConvertTo-Json -Depth 5 | Set-Content -Path $configPath -Encoding UTF8
Restart-Service -Name OpenDscLcm

# Registration happens on startup; give the service a moment and read back
# the node ID it persisted
$nodeId = $null
for ($i = 0; $i -lt 12 -and -not $nodeId; $i++) {
    Start-Sleep -Seconds 5
    $nodeId = (Get-Content -Path $configPath -Raw | ConvertFrom-Json).LCM.PullServer.NodeId
}

if ($nodeId) {
    "Registered with $ServerUrl as node $nodeId"
} else {
    'No node ID yet. Check the Application event log for OpenDsc.Lcm entries.'
    Get-EventLog -LogName Application -Source 'OpenDsc.Lcm' -Newest 5 -ErrorAction SilentlyContinue |
        ForEach-Object { "$($_.EntryType): $($_.Message)" }
}
