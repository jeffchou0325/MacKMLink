"""W5 single confirmed transfer. The Windows user starts the one-shot peer."""
import fcntl
import os
import secrets
import subprocess as sp
import sys
from base64 import b64encode

import pair


def prepare(name,exe,seed,mode):
    leaf=name.split('/')[1]
    cmd=f'W5-{seed}.cmd'
    launcher=rf"""@echo off
setlocal
cd /d "%~dp0{leaf}" || exit /b 1
if exist "W5-{seed}.done" exit /b 1
if exist "W5-{seed}.go" exit /b 1
title NativeKM W5
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "if ((Get-FileHash -LiteralPath '.\NativeKM.exe').Hash -ne '{exe}') {{exit 1}}"
if errorlevel 1 exit /b 1
".\NativeKM.exe" --file-to-{mode} {seed}
> "W5-{seed}.done" echo %errorlevel%
"""
    raw=b64encode(launcher.replace('\n','\r\n').encode('ascii')).decode()
    if pair.powershell(pair.checked(name,exe)+rf"""
if ((& .\NativeKM.exe --console) -ne 'physicalConsoleReady=1') {{exit 1}}
$f=[IO.File]::Open("$HOME\{pair.REMOTE}\{cmd}",'CreateNew','Write','None')
try {{$data=[Convert]::FromBase64String('{raw}');$f.Write($data,0,$data.Length)}} finally {{$f.Dispose()}}
'created'""")!='created':
        raise SystemExit('Launcher unavailable')
    print('Start %USERPROFILE%\\'+pair.REMOTE+'\\'+cmd+' on Windows',flush=True)


def transfer(name,exe,seed,mode):
    # Mac obtains consent and snapshots the source before asking for a link.
    with sp.Popen([pair.PEER,'--file-to-'+mode,seed],stdin=sp.PIPE,stdout=sp.PIPE,text=True) as proc:
        try:
            for line in proc.stdout:
                if line.strip()=='W5 local consent':
                    break
                print(line,end='',flush=True)
            else:
                raise SystemExit('Mac preparation stopped')
            if pair.powershell(pair.checked(name,exe)+rf"""
$until=(Get-Date).AddSeconds(140)
while ((Get-Date) -lt $until) {{
    if(Test-Path -LiteralPath 'W5-{seed}.done'){{exit 1}}
    if(Test-Path -LiteralPath 'W5-{seed}.ready'){{
        $p=@(Get-CimInstance Win32_Process -Filter "Name='NativeKM.exe'" | Where-Object {{
            $_.SessionId -ne 0 -and $_.ExecutablePath -eq "$pwd\NativeKM.exe" -and
            $_.CommandLine.EndsWith('--file-to-{mode} {seed}')
        }})
        if($p.Count -ne 1){{exit 1}}
        New-Item -ItemType File -Path 'W5-{seed}.go' | Out-Null
        'go'
        exit 0
    }}
    Start-Sleep -Milliseconds 300
}}
exit 1""")!='go':
                raise SystemExit('Windows preparation stopped')
            pair.guard()
            out,_=proc.communicate('go\n')
            print(out,flush=True)
        finally:
            if proc.poll() is None:
                proc.stdin.close()
        if proc.returncode:
            raise SystemExit('Mac transfer stopped')
    result=pair.powershell(pair.checked(name,exe)+rf"""
for($i=0;$i -lt 50;$i++){{
    if(Test-Path -LiteralPath 'W5-{seed}.done'){{
        if((Get-Content -LiteralPath 'W5-{seed}.done' -TotalCount 1) -eq '0'){{'ok'}}
        exit 0
    }}
    Start-Sleep -Milliseconds 200
}}""")
    if result!='ok':
        raise SystemExit('Windows completion unconfirmed')
    print('W5 both peers confirmed. Paste into an empty local folder.')


if __name__=='__main__':
    if sys.argv[1:] not in (['win'],['mac']):
        raise SystemExit('desktop_file.py win|mac (destination)')
    os.umask(0o077)
    pair.guard()
    with (pair.BASE.parents[2]/'KMLink-Reconnect.command').open('r+') as lock:
        fcntl.lockf(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        name,exe=pair.existing()
        seed=f'{secrets.randbelow(0xffffffff)+1:08x}'
        prepare(name,exe,seed,sys.argv[1])
        transfer(name,exe,seed,sys.argv[1])
