#Requires -Version 5.1
<#
.SYNOPSIS
    Collects device-manager and driver evidence for a single PnP device.

.DESCRIPTION
    Produces a human-readable console report plus an optional JSON/CSV export.
    Designed for IT support triage: it answers, in order,
        what is the device -> what driver is bound -> why is it not starting
        -> how long has it been failing -> what should I try next.

    No administrator rights are required. Everything here is read-only.

.PARAMETER DeviceMatch
    A substring of the device friendly name or hardware ID. Defaults to the
    Intel I219-V onboard NIC.

.PARAMETER ExportPath
    Folder for the JSON evidence export. Omit to skip the export.

.PARAMETER RedactHostName
    Replaces the computer name with 'LAB-PC' in both the console report and the
    JSON export. Use this for evidence that will be published outside the
    estate; leave it off when working a real ticket, where the host name is the
    identifier you actually need.

.EXAMPLE
    .\Get-DeviceDiagnostics.ps1 -DeviceMatch 'I219-V' -ExportPath .\evidence

.NOTES
    Author : Okwor Valentine Chinonso
    Project: Windows 11 IT Support - device-manager-and-drivers
#>
[CmdletBinding()]
param(
    [string]$DeviceMatch = 'I219-V',
    [string]$ExportPath,
    [switch]$RedactHostName
)

# Publishing evidence usually means dropping the machine name. The collector
# still reports it by default, because on a real ticket the host name is the
# thing you need; -RedactHostName is for the copies that leave the estate.
$hostName = if ($RedactHostName) { 'LAB-PC' } else { $env:COMPUTERNAME }

$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference    = 'SilentlyContinue'

function Section([string]$Text) {
    Write-Host ''
    Write-Host ("  " + $Text) -ForegroundColor Cyan
    Write-Host ("  " + ('-' * $Text.Length)) -ForegroundColor DarkCyan
}

function Line([string]$Label, $Value) {
    if ($null -eq $Value -or "$Value" -eq '') { $Value = '(none)' }
    Write-Host ("  {0,-22}: {1}" -f $Label, $Value)
}

# ---------------------------------------------------------------- host --------
$os  = Get-CimInstance Win32_OperatingSystem
$cs  = Get-CimInstance Win32_ComputerSystem
$bios = Get-CimInstance Win32_BIOS

# -------------------------------------------------------------- device --------
$dev = Get-PnpDevice | Where-Object {
    $_.FriendlyName -like "*$DeviceMatch*" -or $_.InstanceId -like "*$DeviceMatch*"
} | Select-Object -First 1

if (-not $dev) { Write-Host "No device matching '$DeviceMatch' found." -ForegroundColor Red; return }

$props = @{}
foreach ($k in 'DEVPKEY_Device_DriverVersion','DEVPKEY_Device_DriverDate',
               'DEVPKEY_Device_DriverProvider','DEVPKEY_Device_DriverInfPath',
               'DEVPKEY_Device_HardwareIds','DEVPKEY_Device_ProblemCode',
               'DEVPKEY_Device_InstallDate','DEVPKEY_Device_LastArrivalDate') {
    $props[$k] = (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName $k).Data
}

$svc  = Get-CimInstance Win32_SystemDriver | Where-Object Name -eq $dev.Service
$drv  = if ($svc.PathName) {
            $path = $svc.PathName -replace '^\\\?\?\\','' -replace '^\\SystemRoot','C:\Windows'
            if (Test-Path $path) { Get-Item $path } else { $null }
        } else { $null }

$events = Get-WinEvent -FilterHashtable @{
              LogName      = 'System'
              ProviderName = $dev.Service
              StartTime    = (Get-Date).AddDays(-90)
          } | Sort-Object TimeCreated

# ---------------------------------------------------------------- report ------
Clear-Host
Write-Host ''
Write-Host '  DEVICE MANAGER & DRIVER DIAGNOSTIC REPORT' -ForegroundColor White
Write-Host ("  generated {0:yyyy-MM-dd HH:mm:ss}  |  read-only, no admin required" -f (Get-Date)) -ForegroundColor DarkGray

Section '1. HOST'
$model = if ($cs.Model -like "*$($cs.Manufacturer)*") { $cs.Model }
         else { "$($cs.Manufacturer) $($cs.Model)" }
Line 'Computer'   $hostName
Line 'Make/Model' $model
Line 'Operating'  ("{0} (build {1})" -f $os.Caption, $os.BuildNumber)
Line 'BIOS'       ("{0} {1} ({2:yyyy-MM-dd})" -f $bios.Manufacturer, $bios.SMBIOSBIOSVersion, $bios.ReleaseDate)

Section '2. TARGET DEVICE'
Line 'Name'        $dev.FriendlyName
Line 'Instance ID' $dev.InstanceId
Line 'Class'       ("{0}  (service: {1})" -f $dev.Class, $dev.Service)
Line 'Status'      $dev.Status
Line 'Problem'     ("{0} - {1}" -f $dev.Problem, $dev.ProblemDescription)

Section '3. BOUND DRIVER'
Line 'Version'     $props['DEVPKEY_Device_DriverVersion']
Line 'Date'        ("{0:yyyy-MM-dd}" -f [datetime]$props['DEVPKEY_Device_DriverDate'])
Line 'Provider'    $props['DEVPKEY_Device_DriverProvider']
Line 'INF'         $props['DEVPKEY_Device_DriverInfPath']
if ($drv) {
    Line 'Binary'  $drv.FullName
    Line 'File ver' $drv.VersionInfo.FileVersion
    Line 'Signed by' $drv.VersionInfo.CompanyName
}
Line 'Service state' $svc.State

Section '4. HARDWARE IDS'
foreach ($h in $props['DEVPKEY_Device_HardwareIds']) { Write-Host "  $h" }

Section '5. FAILURE HISTORY'
if ($events.Count -eq 0) {
    Write-Host '  No driver events recorded in the last 90 days.' -ForegroundColor DarkGray
} else {
    Line 'Events logged' $events.Count
    Line 'First failure' $events[0].TimeCreated
    Line 'Latest failure' $events[-1].TimeCreated
    Line 'Event ID' ("{0} - {1}" -f $events[-1].Id, ($events[-1].Message -split "`r?`n")[0])
}

Section '6. NETWORK BINDING'
$nics = Get-NetAdapter -IncludeHidden | Where-Object InterfaceDescription -like "*$DeviceMatch*"
$miniportUp = [bool]($nics | Where-Object { $_.MacAddress -and $_.Status })
if ($nics) {
    foreach ($n in $nics) {
        Line 'Adapter'   $n.Name
        Line 'Status'    $(if ($n.Status) { $n.Status } else { 'not started' })
        Line 'MAC'       $n.MacAddress
        Line 'Link speed' $(if ($n.LinkSpeed) { $n.LinkSpeed } else { 'no link' })
    }
} else {
    Write-Host '  No NetAdapter object exists - the miniport never registered.' -ForegroundColor Yellow
}
$inNetsh = (netsh interface show interface | Select-String -SimpleMatch $dev.FriendlyName)
Line 'In netsh list' $(if ($inNetsh) { 'yes' } else { 'no' })

Section '7. VERDICT'
$codes = @{
    1  = 'Code 1  - device not configured correctly'
    3  = 'Code 3  - driver corrupt or out of memory'
    10 = 'Code 10 - device cannot start (FAILED_START)'
    12 = 'Code 12 - not enough free resources'
    18 = 'Code 18 - reinstall the drivers'
    28 = 'Code 28 - no driver installed'
    31 = 'Code 31 - Windows cannot load the drivers for this device'
    43 = 'Code 43 - device reported a failure to Windows'
    45 = 'Code 45 - device not currently connected'
}
$codeNum = [int]$dev.Problem
Write-Host ("  Problem code {0} ({1})" -f $codeNum, $dev.Problem) -ForegroundColor Yellow
Write-Host ("  {0}" -f $codes[$codeNum]) -ForegroundColor Yellow
if ($codeNum -eq 10 -and $events.Count -gt 1 -and -not $miniportUp) {
    Write-Host '  Driver is bound and loaded but the hardware will not initialise.' -ForegroundColor Yellow
    Write-Host '  The miniport never registered, so there is no MAC and no netsh entry.' -ForegroundColor Yellow
    Write-Host '  Next: verify driver currency, then firmware, then hardware.' -ForegroundColor Yellow
}

# ---------------------------------------------------------------- export ------
if ($ExportPath) {
    New-Item -ItemType Directory -Force -Path $ExportPath | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $modelName = if ($cs.Model -like "*$($cs.Manufacturer)*") { $cs.Model } else { "$($cs.Manufacturer) $($cs.Model)" }
    $obj = [ordered]@{
        generatedAt  = (Get-Date).ToString('o')
        host         = [ordered]@{ name=$hostName; model=$modelName; os="$($os.Caption)"; build=$os.BuildNumber; bios=$bios.SMBIOSBIOSVersion }
        device       = [ordered]@{ name=$dev.FriendlyName; instanceId=$dev.InstanceId; class=$dev.Class; service=$dev.Service; status=$dev.Status; problem=$dev.Problem; problemDescription=$dev.ProblemDescription }
        driver       = [ordered]@{ version=$props['DEVPKEY_Device_DriverVersion']; date=$props['DEVPKEY_Device_DriverDate']; provider=$props['DEVPKEY_Device_DriverProvider']; inf=$props['DEVPKEY_Device_DriverInfPath']; binary=$drv.FullName; fileVersion=$drv.VersionInfo.FileVersion }
        hardwareIds  = $props['DEVPKEY_Device_HardwareIds']
        failureHistory = [ordered]@{ count=$events.Count; first=if($events.Count){$events[0].TimeCreated}else{$null}; last=if($events.Count){$events[-1].TimeCreated}else{$null} }
        networkBinding = [ordered]@{ netAdapterPresent = [bool]$nics; mac = if($nics){$nics[0].MacAddress}else{$null}; listedInNetsh = [bool]$inNetsh }
    }
    $file = Join-Path $ExportPath "device-diagnostics-$stamp.json"
    $obj | ConvertTo-Json -Depth 6 | Set-Content -Path $file -Encoding UTF8
    Write-Host ''
    Write-Host "  Evidence exported: $file" -ForegroundColor Green
}
Write-Host ''
