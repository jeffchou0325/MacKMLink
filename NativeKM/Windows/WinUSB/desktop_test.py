"""W4/W6 authorized interactive test only. Both desktop clipboards will be replaced."""
import fcntl
import os
import secrets
import subprocess as sp
import sys
import pair

def verify(name,exe):
    pair.guard()
    if sp.run(['pgrep','-ix','U3MacKMLink|GoBridgeDemonU3|U3MacKMLinkShell|Heartbeat30|peer'],
              stdout=sp.DEVNULL).returncode!=1:
        raise SystemExit('Mac owner busy or unknown')
    print(pair.powershell(pair.checked(name,exe)+r'''
quser | Select-Object -Skip 1 | ForEach-Object {$_ -replace '^\s*>?\S+\s+', ''}
if ((Get-Process NativeKM,LinkEngKM,SmartData,SDLStarter,LEWD -ErrorAction SilentlyContinue)) {exit 8}
if ((& .\NativeKM.exe --console) -ne 'physicalConsoleReady=1') {exit 9}
if ($env:USERNAME -ne 'DarkRoom') {exit 10}
"console=ready"'''),flush=True)

def test(resident=False):
    name,exe=pair.existing()
    verify(name,exe)
    seed=f'{secrets.randbelow(0xffffffff)+1:08x}'
    task=('NativeKM-W6-' if resident else 'NativeKM-W4-')+secrets.token_hex(8)
    print('temporary task='+task,flush=True)
    mode='--resident-desktop-test' if resident else '--clip-desktop-test'
    args=mode+' '+seed
    wait=rf"""$until=(Get-Date).AddSeconds(90)
while(!(Test-Path 'W6-{seed}.ready') -and (Get-Date) -lt $until){{Start-Sleep -Milliseconds 200}}
""" if resident else ''
    gate=rf"""if(!(Test-Path 'W6-{seed}.ready')){{Start-Sleep -Milliseconds 100;continue}}
New-Item -ItemType File -Path 'W6-{seed}.go' | Out-Null""" if resident else ""
    expected=pair.remote_dir(name)+rf"""
$tn='{task}'
$binary=(Resolve-Path -LiteralPath '.\NativeKM.exe').Path
"""
    try:
        output=pair.powershell(expected+rf"""
if((Get-FileHash $binary).Hash -ne '{exe}'){{exit 8}}
$a=New-ScheduledTaskAction -Execute $binary -Argument '{args}' -WorkingDirectory $pwd.Path
$p=New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\DarkRoom" -LogonType Interactive -RunLevel Limited
$s=New-ScheduledTaskSettingsSet -Priority {6 if resident else 7} -ExecutionTimeLimit (New-TimeSpan -Minutes 4) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $tn -Action $a -Principal $p -Settings $s | Out-Null
Start-ScheduledTask -TaskName $tn
{wait}
for($i=0;$i -lt 35;$i++){{
    $peers=@(Get-CimInstance Win32_Process -Filter "Name='NativeKM.exe'" | Where-Object {{
        $_.SessionId -ne 0 -and $_.ExecutablePath -eq $binary -and $_.CommandLine.EndsWith('{args}')
    }})
    if($peers.Count -eq 1){{
        {gate}
        'ready';exit 0
    }}
    Start-Sleep -Milliseconds 175
}}
(Get-ScheduledTaskInfo -TaskName $tn).LastTaskResult
""")
        if output!='ready':
            raise SystemExit('interactive startup failed: '+output)
        local=sp.run([pair.PEER,mode,seed],timeout=195)
        result=pair.powershell(expected+r'''
for($i=0;$i -lt 70;$i++){
    if((Get-ScheduledTask -TaskName $tn).State -ne 'Running'){break}
    Start-Sleep -Milliseconds 250
}
(Get-ScheduledTaskInfo -TaskName $tn).LastTaskResult
''')
        print(f'Mac result={local.returncode} Windows result={result}',flush=True)
        if local.returncode or result!='0':
            print(pair.powershell(expected+rf"""
if(Test-Path 'status-{seed}.txt'){{
    $line=Get-Content 'status-{seed}.txt' -TotalCount 1
    if($line -match '^[A-Za-z0-9]{{1,40}} [0-9]{{1,10}}$'){{$line}}
}}
"""))
            raise SystemExit('interactive test incomplete')
    finally:
        # Remove only our exact, triggerless task. Never kill other processes.
        cleanup=pair.powershell(expected+rf"""
$t=Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
if($t){{
    if($t.Actions.Count -ne 1 -or $t.Actions[0].Execute -ne $binary -or $t.Actions[0].Arguments -ne '{args}'){{exit 11}}
    if($t.State -eq 'Running'){{Stop-ScheduledTask -TaskName $tn}}
    Unregister-ScheduledTask -TaskName $tn -Confirm:$false
}}
if(Get-ScheduledTask | Where-Object TaskName -eq $tn){{exit 12}}
'removed'
""")
        if cleanup!='removed':raise SystemExit('cleanup unverified')
        print('temporary task removed',flush=True)
    print('PASS W6 desktop integrated USB' if resident else 'PASS W4 native desktop synthetic USB roundtrip and idle')

if __name__=='__main__':
    if sys.argv[1:] not in (['--replace-with-synthetic'],['--resident','--replace-with-synthetic']):
        raise SystemExit('Requires authorization to replace both desktop clipboards and use a temporary task.')
    os.umask(0o077)
    with (pair.BASE.parents[2]/'KMLink-Reconnect.command').open('r+') as lock:
        fcntl.lockf(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        try:
            test(resident=sys.argv[1]=="--resident")
        except sp.CalledProcessError as exc:
            if exc.stdout:print(exc.stdout)
            raise SystemExit(f'Command failed rc={exc.returncode}')
