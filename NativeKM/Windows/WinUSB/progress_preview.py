"""Run only with consent for a limited interactive task. No USB or clipboard."""
import fcntl
from pathlib import Path
import secrets
import subprocess
import tempfile

import pair


def preview():
    name, exe = pair.existing()
    source = pair.BASE / 'ProgressProbe.cpp'
    # Use a fresh subdirectory so a previous result can never be mistaken for this one.
    tag = 'preview-' + secrets.token_hex(8)
    root = name + '/' + tag
    check = pair.checked(name, exe)
    pair.powershell(check + f"New-Item -ItemType Directory -Path '{tag}' | Out-Null")
    with tempfile.TemporaryDirectory(dir=pair.BASE/'.build') as tmp:
        build = Path(tmp)/'preview.cmd'
        base = (pair.BASE/'build.cmd').read_text()
        setup = base.split('rc /nologo')[0]
        flags = next(line for line in base.splitlines() if line.startswith('cl '))
        flags = flags.replace('NativeKM.exe main.cpp NativeKM.res', 'Preview.exe ProgressProbe.cpp /I..')
        build.write_text(setup + flags + ' /link /SUBSYSTEM:WINDOWS\nexit /b %errorlevel%\n')
        pair.guard()
        pair.run(pair.SCP + [source, build, pair.HOST+':'+root+'/'])
        hashes = [pair.digest(source), pair.digest(build)]
    headers = [f for f in pair.FILES if f.endswith('.hpp')]
    for start in range(0, len(headers), 8):
        pair.powershell(check + ''.join(
            f"if((Get-FileHash {f}).Hash -ne '{pair.digest(pair.BASE/f)}'){{exit 8}}\n"
            for f in headers[start:start+8]))
    prefix = check + f"Set-Location '{tag}'\n"
    sha = pair.powershell(prefix + rf'''
if((Get-FileHash ProgressProbe.cpp).Hash -ne '{hashes[0]}' -or (Get-FileHash preview.cmd).Hash -ne '{hashes[1]}'){{exit 8}}
& .\preview.cmd | Out-Host
if($LASTEXITCODE){{exit 2}}
(Get-FileHash Preview.exe).Hash''').splitlines()[-1]
    if not pair.re.fullmatch('[0-9A-F]{64}', sha):
        raise SystemExit('Unverified preview binary')
    prefix += f"$t='NativeKM-{tag}';$b=(Resolve-Path Preview.exe).Path\n"
    try:
        result = pair.powershell(prefix + rf'''
if($env:USERNAME -ne 'DarkRoom' -or (Get-FileHash $b).Hash -ne '{sha}'){{exit 8}}
$a=New-ScheduledTaskAction -Execute $b -WorkingDirectory $pwd.Path
$p=New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\DarkRoom" -LogonType Interactive -RunLevel Limited
$s=New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $t -Action $a -Principal $p -Settings $s | Out-Null
Start-ScheduledTask -TaskName $t
for($i=0;$i -lt 125;$i++){{
    Start-Sleep -Milliseconds 300
    if((Test-Path Preview.result) -and (Get-ScheduledTask -TaskName $t).State -ne 'Running'){{break}}
}}
(Get-ScheduledTaskInfo -TaskName $t).LastTaskResult
Get-Content Preview.result''')
        print(result)
        if not result.startswith('0\n') or not result.endswith('PASS consecutive progress'):
            raise SystemExit('Preview failed')
    finally:
        print(pair.powershell(prefix + r'''
$r=Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
if($r){
    if($r.Actions.Count -ne 1 -or $r.Actions[0].Execute -ne $b){exit 11}
    Unregister-ScheduledTask -TaskName $t -Confirm:$false
}
if(Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue){exit 12}
'Preview task removed' '''))


if __name__ == '__main__':
    with (pair.BASE.parents[2]/'KMLink-Reconnect.command').open('r+') as lock:
        fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            preview()
        except subprocess.CalledProcessError as error:
            print((error.stdout or '')[:1000])
            raise SystemExit(error.returncode)
