$ErrorActionPreference = 'Stop'
$lines = @(& (Join-Path $PSScriptRoot 'KMLink-Diagnostics.ps1') -Offline)
if (($lines -join '') -match 'Private|InstanceId|MainWindowTitle|\.exe') { throw 'Sensitive fixture leaked' }
$rows = @($lines | ForEach-Object { ConvertFrom-Json -InputObject $_ })
if (!$rows[0].details.simulation -or $rows[-1].kind -ne 'end') { throw 'Incomplete run' }
$state = ($rows | Where-Object kind -eq 'snapshot').details
if ($state.processes.Count -ne 1 -or $state.processes[0].pid -ne 42 -or !$state.processes[0].mainWindow) { throw 'Process filter' }
if ($state.devices.Count -ne 1 -or $state.devices[0].usb -ne 'VID_0EA0&PID_7301') { throw 'USB filter' }
$power = ($rows | Where-Object kind -eq 'usbSelectiveSuspend').details
if ($power.acIndex -ne '0x00000001' -or $power.dcIndex -ne '0x00000000') { throw 'Power summary' }
if (@($rows | Where-Object kind -eq 'coverage').Count -ne 5) { throw 'Event coverage' }
if (@($rows | Where-Object kind -eq 'event').Count -ne 4) { throw 'Event filter' }
Write-Output 'PASS synthetic Windows report: process, window, USB, power, event coverage, filtering, redaction'
