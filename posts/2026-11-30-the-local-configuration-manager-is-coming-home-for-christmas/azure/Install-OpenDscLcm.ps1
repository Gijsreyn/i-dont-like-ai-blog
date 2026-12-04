<#
.SYNOPSIS
    Installs Microsoft DSC and the OpenDSC LCM on a Windows node.

.DESCRIPTION
    Intended to run through Azure Run Command (RunPowerShellScript), which
    executes the script as SYSTEM with Windows PowerShell 5.1. Downloads the
    DSC release archive and the OpenDSC LCM installer from GitHub, installs
    both, and adds dsc.exe to the machine PATH.
#>
param(
    [string]$DscVersion = '3.3.0',
    [string]$OpenDscVersion = '0.5.1'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$work = Join-Path $env:TEMP 'opendsc-bootstrap'
New-Item -ItemType Directory -Path $work -Force | Out-Null

function Get-ReleaseAsset {
    param([string]$Uri, [string]$OutFile)

    # GitHub release downloads redirect to a CDN that occasionally drops the
    # connection mid-transfer. Retry a few times before giving up.
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $OutFile
            return
        }
        catch {
            if ($attempt -eq 3) { throw }
            "download attempt $attempt failed: $($_.Exception.Message.Trim()); retrying"
            Start-Sleep -Seconds (5 * $attempt)
        }
    }
}

# 1. Microsoft DSC: the engine the LCM invokes
$dscRoot = 'C:\Program Files\DSC'
$dscArchive = "DSC-$DscVersion-x86_64-pc-windows-msvc.zip"
$dscZip = Join-Path $work $dscArchive
Get-ReleaseAsset `
    -Uri "https://github.com/PowerShell/DSC/releases/download/v$DscVersion/$dscArchive" `
    -OutFile $dscZip
Expand-Archive -Path $dscZip -DestinationPath $dscRoot -Force

$dscExe = Get-ChildItem -Path $dscRoot -Filter dsc.exe -Recurse | Select-Object -First 1
if (-not $dscExe) { throw "dsc.exe was not found under $dscRoot after extraction." }

$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
if (($machinePath -split ';') -notcontains $dscExe.DirectoryName) {
    [Environment]::SetEnvironmentVariable('Path', "$machinePath;$($dscExe.DirectoryName)", 'Machine')
}

# 2. OpenDSC LCM: registers the OpenDscLcm Windows service
$msiName = "OpenDSC.Lcm-$OpenDscVersion.msi"
$msi = Join-Path $work $msiName
Get-ReleaseAsset `
    -Uri "https://github.com/opendsc/opendsc/releases/download/v$OpenDscVersion/$msiName" `
    -OutFile $msi

$install = Start-Process -FilePath msiexec.exe -Wait -PassThru `
    -ArgumentList "/i `"$msi`" /qn /norestart /l*v `"$work\lcm-install.log`""
if ($install.ExitCode -ne 0) {
    throw "The OpenDSC LCM installer exited with code $($install.ExitCode). See $work\lcm-install.log."
}

# 3. Report what ended up on the machine
"dsc: $((& $dscExe.FullName --version) -replace '^dsc\s+', '')"
Get-Service -Name OpenDscLcm | ForEach-Object { "service: $($_.Name) is $($_.Status)" }
