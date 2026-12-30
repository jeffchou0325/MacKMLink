"""Guard the NativeKM desktop handoff task. Only a caller with live approval runs it."""
CONSOLE = r'''
function Resolve-KMConsole {
 if($env:USERNAME -ne 'DarkRoom' -or (Get-Process consent,LogonUI -ErrorAction SilentlyContinue)){throw 'desktop unavailable'}
 $rows=@(quser.exe $env:USERNAME | Where-Object {$_ -match '^\s*>?\s*DarkRoom\s+console\s+([1-9]\d*)\s+'})
 if($LASTEXITCODE -or $rows.Count -ne 1){throw 'console ambiguous'}
 $sid=[int]$Matches[1]
 $shell=@(Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$sid")
 if($shell.Count -ne 1 -or (Invoke-CimMethod -InputObject $shell[0] -MethodName GetOwnerSid).Sid -ne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value){throw 'shell identity'}
 if((& .\NativeKM.exe --console | Out-String).Trim() -ne 'physicalConsoleReady=1' -or $LASTEXITCODE){throw 'locked'}
 return "$sid/$($shell[0].ProcessId)"
}
'''
# RunEx flag 4 selects the session. Never ignore task constraints or elevate.
START = r'''
$svc=New-Object -ComObject Schedule.Service
$svc.Connect()
$job=$svc.GetFolder('\').GetTask($t)
$def=$job.Definition
if($def.Principal.LogonType -ne 3 -or $def.Principal.RunLevel -ne 0 -or $def.Actions.Count -ne 1 -or $def.Actions.Item(1).Path -ne $b -or $def.Actions.Item(1).Arguments -ne $arg -or $def.Actions.Item(1).WorkingDirectory -ne $pwd.Path){throw 'task changed'}
if((Resolve-KMConsole) -ne $before){throw 'session changed'}
$session=[int]($before.Split('/')[0])
try{$instance=$job.RunEx($null,4,$session,"$env:COMPUTERNAME\DarkRoom")}
catch{"RunEx failed session=$session HRESULT=0x{0:X8}" -f $_.Exception.GetBaseException().HResult;exit 16}
if(!$instance){throw 'no instance'}
for($i=0;$i -lt 150;$i++){
 $state=(Get-ScheduledTask -TaskName $t -TaskPath '\').State
 $rc=(Get-ScheduledTaskInfo -TaskName $t -TaskPath '\').LastTaskResult
 if($state -eq 'Ready' -and $rc -notin 267009,267011,267045){break}
 Start-Sleep -Milliseconds 200
}
if($state -ne 'Ready' -or $rc -ne 0){
 "session=$session state=$state result=0x{0:X8}" -f $rc
 exit 17
}
if((Resolve-KMConsole) -ne $before){throw 'session changed after action'}
0
'''


def scripts(prefix, digest, seed):
    """Separate registration from start to fit darkroom-ps's encoded command limit."""
    import re
    if not re.fullmatch('[A-F0-9]{64}', digest) or not re.fullmatch('[0-9a-f]{8}', seed):
        raise ValueError('invalid handoff identity')
    registration = prefix + CONSOLE + r'''
$before=Resolve-KMConsole
if((Get-FileHash $b).Hash -ne 'HASH' -or (Test-Path 'KM-SEED.result')){exit 8}
$a=New-ScheduledTaskAction -Execute $b -Argument $arg -WorkingDirectory $pwd.Path
$p=New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\DarkRoom" -LogonType Interactive -RunLevel Limited
$s=New-ScheduledTaskSettingsSet -Priority 6 -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $t -Action $a -Principal $p -Settings $s|Out-Null
$before
'''.replace('HASH', digest).replace('SEED', seed)

    def launch(before):
        if not re.fullmatch('[1-9][0-9]*/[1-9][0-9]*', before):
            raise ValueError('invalid session identity')
        return (prefix + CONSOLE + f"\n$before='{before}'\n"
                + "if((Get-FileHash $b).Hash -ne '" + digest + "'){exit 8}\n"
                + START + f"\nGet-Content -Encoding UTF8 'KM-{seed}.result'\n")
    return registration, launch
