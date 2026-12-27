"""Explicitly authorized interactive Windows test only. Replaces clipboard with synthetic data."""
import fcntl
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
import pair


def probe():
    name, exe = pair.existing()
    tag = 'Paste-' + secrets.token_hex(6)
    task = 'NativeKM-' + tag
    prefix = pair.checked(name,exe) + f"$t='{task}'\n$root=Join-Path $pwd.Path '{tag}'\n"
    print('probe',tag,flush=True)
    pair.powershell(prefix+"New-Item -ItemType Directory -Path $root|Out-Null")
    prefix += "Set-Location -LiteralPath $root\n"
    try:
        with tempfile.TemporaryDirectory(dir=pair.BASE/'.build') as tmp:
            base=(pair.BASE/'build.cmd').read_text()
            flags=next(line for line in base.splitlines() if line.startswith('cl '))
            flags=flags.replace('NativeKM.exe main.cpp NativeKM.res','Source.exe ShellPasteProbe.cpp /I..')
            build=Path(tmp)/'test.cmd'
            build.write_text(base.split('rc /nologo')[0]+flags+' /link /SUBSYSTEM:WINDOWS\nexit /b %errorlevel%\n')
            files=[build,pair.BASE/'ShellPasteProbe.cpp',pair.BASE/'ShellPasteUI.cs']
            pair.guard()
            pair.run(pair.SCP+files+[pair.HOST+':'+name+'/'+tag+'/'])
            hashes={f.name:pair.digest(f) for f in files}
        hashes.update({'..\\'+h:pair.digest(pair.BASE/h) for h in pair.FILES if h.endswith('.hpp')})
        checks=list(f"if((Get-FileHash '{f}').Hash -ne '{sha}'){{exit 8}}\n" for f,sha in hashes.items())
        for i in range(0,len(checks),8):
            pair.powershell(prefix+"".join(checks[i:i+8]))
        output=pair.powershell(prefix+r'''
& .\test.cmd
if($LASTEXITCODE){exit 2}
$d="$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319"
& "$d\csc.exe" /nologo /utf8output /target:winexe /r:System.Windows.Forms.dll /r:Microsoft.CSharp.dll "/r:$d\WPF\UIAutomationClient.dll" "/r:$d\WPF\UIAutomationTypes.dll" "/r:$d\WPF\WindowsBase.dll" ShellPasteUI.cs
if($LASTEXITCODE){exit 3}
(Get-FileHash Source.exe).Hash
(Get-FileHash ShellPasteUI.exe).Hash''')
        sha=output.splitlines()[-2:]
        if len(sha)!=2 or not all(pair.re.fullmatch('[0-9A-F]{64}',h) for h in sha):
            raise RuntimeError('build failed')
        print('verified build',flush=True)
        remaining='--remaining' in sys.argv
        if remaining:
            pair.powershell(prefix+"New-Item -ItemType File 'remaining.flag'|Out-Null")
        result=pair.powershell(prefix+rf'''
$b=(Resolve-Path ShellPasteUI.exe).Path
if($env:USERNAME -ne 'DarkRoom' -or (Get-FileHash $b).Hash -ne '{sha[1]}' -or (Get-FileHash Source.exe).Hash -ne '{sha[0]}'){{exit 8}}
$a=New-ScheduledTaskAction -Execute $b -WorkingDirectory $root
$p=New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\DarkRoom" -LogonType Interactive -RunLevel Limited
$s=New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 2) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $t -Action $a -Principal $p -Settings $s|Out-Null
Start-ScheduledTask -TaskName $t
for($i=0;$i -lt 250;$i++){{
 Start-Sleep -Milliseconds 500
 if($i -gt 3 -and (Get-ScheduledTask -TaskName $t).State -ne 'Running'){{break}}
}}
(Get-ScheduledTaskInfo -TaskName $t).LastTaskResult
Get-Content probe.txt''')
        print(result,flush=True)
        if not result.startswith('0\n') or not all('PASS '+s in result for s in (('toolbar','collision') if remaining else ('menu','context','toolbar','collision'))):
            raise SystemExit('Incomplete Explorer acceptance')
    finally:
        print(pair.powershell(prefix+r'''
$r=Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
if($r){
 if($r.Actions.Count -ne 1 -or $r.Actions[0].Execute -ne "$root\ShellPasteUI.exe" -or $r.State -eq 'Running'){exit 11}
 Unregister-ScheduledTask -TaskName $t -Confirm:$false
}
if(Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue){exit 12}
'task removed'
if((Get-Item -LiteralPath $root).Attributes -band [IO.FileAttributes]::ReparsePoint){exit 13}
Set-Location ..
function Remove-ProbeItem([string]$path,[bool]$directory) {
 for($attempt=0;$attempt -lt 20;$attempt++){
  if(!(Test-Path -LiteralPath $path)){return}
  if((Get-Item -Force -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint){exit 13}
  try {
   if($directory){[IO.Directory]::Delete($path,$false)}else{[IO.File]::Delete($path)}
   return
  } catch [IO.IOException] { Start-Sleep -Milliseconds 250 }
 }
 exit 16
}
Remove-ProbeItem "$root\KM-Paste-Test" $true
$items=@(Get-ChildItem -LiteralPath $root -Force)
$items | ForEach-Object {
 if($_.PSIsContainer -or $_.Attributes -band [IO.FileAttributes]::ReparsePoint -or $_.Name -notmatch '^(ShellPasteProbe\.(cpp|obj)|ShellPasteUI\.(cs|exe)|Source\.exe|probe\.txt|remaining\.flag|test\.cmd|[123]\.(ready|stop|early|invoke|requested|async))$'){exit 14}
}
foreach($item in $items){Remove-ProbeItem $item.FullName $false}
Remove-ProbeItem $root $true
if(Test-Path -LiteralPath $root){exit 15}
'probe files removed'
exit 0 '''),flush=True)


if __name__=='__main__':
    if sys.argv[1:] not in (['--replace-with-synthetic'],['--replace-with-synthetic','--remaining']):
        raise SystemExit('Requires consent: --replace-with-synthetic')
    pair.guard()
    with (pair.BASE.parents[2]/'KMLink-Reconnect.command').open('r+') as lock:
        fcntl.lockf(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        try:
            probe()
        except subprocess.CalledProcessError as e:
            print((e.stdout or '')[:900])
            raise SystemExit(e.returncode)
