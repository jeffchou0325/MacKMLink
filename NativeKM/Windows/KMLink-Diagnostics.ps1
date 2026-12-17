# Windows PowerShell 5.1 compatible. No elevation or configuration changes.
[CmdletBinding()]
param(
    [ValidateRange(0,900)][int]$Seconds = 180,
    [ValidateRange(1,48)][int]$Hours = 6,
    [switch]$Offline
)
$ErrorActionPreference = 'Stop'
$pattern = '(?i)kmlink|km[-_ ]?link|go[! _-]?bridge|smartkmlink'
$devicePattern = '(?i)VID_0EA0&PID_[0-9A-F]{4}'
$script:roots = @{}
$script:report = $null

function Write-Record([string]$Kind, $Fields, [datetime]$When = (Get-Date)) {
    $row = [ordered]@{ utc = $When.ToUniversalTime().ToString('o'); kind = $Kind; details = $Fields }
    $line = ConvertTo-Json -InputObject $row -Depth 5 -Compress
    if ($Offline) { Write-Output $line }
    else { Add-Content -LiteralPath $script:report -Value $line -Encoding UTF8 }
}

function Get-LinkProcesses {
    foreach ($p in @(Get-Process)) {
        if ($p.ProcessName -notmatch $pattern) { continue }
        $window = $null
        $started = $null
        try { $window = ($p.MainWindowHandle.ToInt64() -ne 0) } catch {}
        try { $started = $p.StartTime.ToUniversalTime().ToString('o') } catch {}
        try {
            if ($p.Path -and [IO.Path]::GetFileName($p.Path) -match $pattern) {
                $script:roots[[IO.Path]::GetDirectoryName($p.Path)] = $true
            }
        } catch {}
        [ordered]@{ process = $p.ProcessName; pid = $p.Id; started = $started; mainWindow = $window }
    }
}

function Get-LinkDevices {
    foreach ($device in @(Get-PnpDevice -PresentOnly -ErrorAction Stop)) {
        $id = [regex]::Match([string]$device.InstanceId, $devicePattern).Value
        if (!$id -and $device.FriendlyName -notmatch $pattern) { continue }
        [ordered]@{ usb = $id; class = $device.Class; status = $device.Status }
    }
}

function Get-PowerSummary {
    $lines = & powercfg.exe /QUERY SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3
    if ($LASTEXITCODE -ne 0) { return 'unavailable' }
    $selected = $false
    $values = @(
        foreach ($line in $lines) {
            if ($line -match '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}') {
                $selected = $line -match '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
            } elseif ($selected -and $line -match '(0x[0-9a-f]{8})\s*$') { $Matches[1] }
        }
    )
    if ($values.Count -ne 2) { return 'notReported' }
    return [ordered]@{ acIndex = $values[0]; dcIndex = $values[1] }
}

function Write-EventHistory([datetime]$Start) {
    $queries = @(
        @{ LogName='System'; ProviderName='Microsoft-Windows-Kernel-Power'; Id=42,107,506,507 },
        @{ LogName='System'; ProviderName='Microsoft-Windows-Power-Troubleshooter'; Id=1 },
        @{ LogName='System'; ProviderName='Microsoft-Windows-Kernel-PnP' },
        @{ LogName='Microsoft-Windows-Kernel-PnP/Configuration' },
        @{ LogName='Application'; Id=1000,1001,1002 }
    )
    foreach ($query in $queries) {
        $query.StartTime = $Start
        $count = 0
        $state = 'ok'
        try {
            $events = @(Get-WinEvent -FilterHashtable $query -MaxEvents 1000 -ErrorAction Stop)
            if ($events.Count -eq 1000) { $state = 'limited' }
            foreach ($e in $events) {
                if ($query.LogName -eq 'Application' -and $e.ToXml() -notmatch $pattern) { continue }
                if ($e.ProviderName -like '*PnP*' -and $e.ToXml() -notmatch "$devicePattern|$pattern") { continue }
                Write-Record 'event' ([ordered]@{ provider=$e.ProviderName; id=$e.Id }) $e.TimeCreated
                $count++
            }
        } catch {
            if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { $state = 'noEvents' }
            else { $state = 'unavailable' }
        }
        Write-Record 'coverage' ([ordered]@{ log=$query.LogName; provider=$query.ProviderName; state=$state; matches=$count })
    }
}

function Write-LogInventory {
    foreach ($parent in @($env:LOCALAPPDATA,$env:APPDATA,$env:ProgramData)) {
        if (!$parent) { continue }
        foreach ($name in @('KMLink','U3KMLink','GoBridge','OTi','SmartKMLink')) {
            $script:roots[(Join-Path $parent $name)] = $true
        }
    }
    $seen = @{}
    $unavailable = 0
    $latest = $null
    foreach ($root in $script:roots.Keys) {
        foreach ($dir in @($root,(Join-Path $root 'Logs'))) {
            try {
                if (!(Test-Path -LiteralPath $dir -PathType Container)) { continue }
                foreach ($file in @(Get-ChildItem -LiteralPath $dir -Filter '*.log' -File)) {
                    $seen[$file.FullName] = $true
                    if (!$latest -or $file.LastWriteTimeUtc -gt $latest) { $latest = $file.LastWriteTimeUtc }
                }
            } catch { $unavailable++ }
        }
    }
    if ($latest) { $latest = $latest.ToString('o') }
    Write-Record 'logInventory' ([ordered]@{ candidates=$seen.Count; latestUtc=$latest; unavailable=$unavailable })
}

function Watch-Link {
    $start = Get-Date
    Write-Record 'start' ([ordered]@{ offset=[DateTimeOffset]::Now.Offset.ToString(); seconds=$Seconds; historyHours=$Hours; simulation=[bool]$Offline })
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $last = ''
    $samples = 0
    do {
        $snapshot = [ordered]@{}
        try { $snapshot.processes = @(Get-LinkProcesses | Sort-Object { $_.pid }) }
        catch { $snapshot.processes = 'unavailable' }
        try { $snapshot.devices = @(Get-LinkDevices | Sort-Object { "$($_.usb) $($_.class) $($_.status)" }) }
        catch { $snapshot.devices = 'unavailable' }
        $samples++
        $current = ConvertTo-Json -InputObject $snapshot -Compress -Depth 4
        if ($current -ne $last) {
            Write-Record 'snapshot' $snapshot
            $last = $current
        }
        if ($clock.Elapsed.TotalSeconds -ge $Seconds) { break }
        Start-Sleep -Milliseconds 1000
    } while ($true)
    Write-Record 'samplingEnd' ([ordered]@{ samples=$samples; elapsedMs=$clock.ElapsedMilliseconds })
    try { $power = Get-PowerSummary } catch { $power = 'unavailable' }
    Write-Record 'usbSelectiveSuspend' $power
    Write-EventHistory ($start.AddHours(-$Hours))
    Write-LogInventory
    Write-Record 'end' @{}
}

if ($Offline) {
    # Fixture functions shadow Windows commands in script scope only.
    $Seconds = 0
    function Get-Process {
        [pscustomobject]@{ ProcessName='U3KMLink'; Id=42; MainWindowHandle=[IntPtr]1; StartTime=(Get-Date); Path=$null }
        [pscustomobject]@{ ProcessName='PrivateApp'; Id=1 }
    }
    function Get-PnpDevice {
        [pscustomobject]@{ InstanceId='USB\VID_0EA0&PID_7301\PrivateSerial'; Class='USB'; Status='OK' }
        [pscustomobject]@{ InstanceId='USB\VID_0000&PID_1234\PrivateSerial'; FriendlyName='PrivateName' }
    }
    function powercfg.exe {
        $script:LASTEXITCODE = 0
        '48e6b7a6-50f5-4782-a5d4-53bb8f07e226','AC: 0x00000001','DC: 0x00000000'
    }
    function Get-WinEvent {
        param($FilterHashtable)
        $event = [pscustomobject]@{ ProviderName='Microsoft-Windows-Kernel-PnP'; Id=410; TimeCreated=(Get-Date) }
        Add-Member -InputObject $event -MemberType ScriptMethod -Name ToXml -Value { 'USB\VID_0EA0&PID_7301\PrivateSerial' }
        $event
    }
    function Write-LogInventory { Write-Record 'logInventory' @{ candidates=0 } }
    Watch-Link
    return
}
if ($env:OS -ne 'Windows_NT') { throw 'Windows only. Use -Offline for synthetic data.' }
$script:report = Join-Path $PSScriptRoot ("KMLink-{0}-{1}.jsonl" -f (Get-Date -Format 'yyyyMMdd-HHmmss'),[guid]::NewGuid().ToString('N').Substring(0,8))
New-Item -ItemType File -Path $script:report -ErrorAction Stop | Out-Null
Write-Host "Recording for $Seconds seconds. Output: $script:report"
Watch-Link
Write-Host 'Finished.'
