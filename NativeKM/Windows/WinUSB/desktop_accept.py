"""W5 opt-in physical Explorer / Finder probe. Requires temporary task consent."""
import fcntl
import os
import secrets
import subprocess as sp
import sys
import time
import select
import pair
import desktop_test

MAC=pair.BASE/'.build/finderprobe'


def build(name,exe):
    pair.run(['swiftc','-warnings-as-errors','-O','-module-cache-path',pair.BASE/'.build/swift-cache',
              pair.BASE/'FinderProbe.swift','-o',MAC])
    src=pair.BASE/'ExplorerProbe.cs'
    pair.guard()
    pair.run(pair.SCP+[src,pair.HOST+':'+name+'/'])
    result=pair.powershell(pair.checked(name,exe)+rf"""
if((Get-FileHash ExplorerProbe.cs).Hash -ne '{pair.digest(src)}'){{exit 8}}
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /codepage:65001 /r:System.Drawing.dll /target:winexe /r:Microsoft.CSharp.dll /r:System.Windows.Forms.dll ExplorerProbe.cs
if($LASTEXITCODE){{exit 9}}
(Get-FileHash ExplorerProbe.exe).Hash""")
    if not pair.re.fullmatch('[A-F0-9]{64}',result):
        raise SystemExit('Desktop build unverified')
    return result


def bridge_id():
    report=sp.check_output(['/usr/sbin/ioreg','-p','IOUSB','-w0'],text=True,timeout=4)
    found=pair.re.findall(r'SmartKMLink@([a-f0-9]+).*?id (0x[0-9a-f]+)',report)
    if len(found)>1 or 'IOUSBHostDevice' not in report:
        raise SystemExit('Cannot establish unique USB topology')
    return found[0] if found else None


def test(name,exe,probe,dest,resident=False,manual=False,reopen=False,hotplug=False):
    desktop_test.verify(name,exe)
    seed=f'{secrets.randbelow(0xffffffff)+1:08x}'
    task=('NativeKM-W7-' if resident else 'NativeKM-W5-')+secrets.token_hex(8)
    args=seed+' '+dest+(' resident' if resident else '')
    print(('W7' if resident else 'W5')+' desktop destination='+dest+' temporary task='+task,flush=True)
    prefix=pair.remote_dir(name)+rf"""
$tn='{task}'
$binary=(Resolve-Path -LiteralPath '.\ExplorerProbe.exe').Path
"""
    def mac(pid,action):
        sp.run([MAC,seed,("mac" if dest=="keys" else dest),str(pid),action]+(["direct"] if resident else []),check=True,timeout=35)
    def remote(code):
        return pair.powershell(prefix+code)
    mac(os.getpid(),'prepare')
    peer=None
    try:
        if remote(rf"""
if((Get-FileHash $binary).Hash -ne '{probe}' -or (Get-FileHash NativeKM.exe).Hash -ne '{exe}'){{exit 8}}
$a=New-ScheduledTaskAction -Execute $binary -Argument '{args}' -WorkingDirectory $pwd.Path
$p=New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\DarkRoom" -LogonType Interactive -RunLevel Limited
$s=New-ScheduledTaskSettingsSet -Priority {6 if resident else 7} -ExecutionTimeLimit (New-TimeSpan -Minutes 4) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $tn -Action $a -Principal $p -Settings $s | Out-Null
Start-ScheduledTask -TaskName $tn
'started'""")!='started':
            raise SystemExit('Task not started')
        if resident:
            started=remote(rf"""
for($i=0;$i -lt 300;$i++){{
    if(Test-Path 'W5-{seed}.pid'){{'ready';exit 0}}
    Start-Sleep -Milliseconds 150
}}
(Get-ScheduledTaskInfo -TaskName $tn).LastTaskResult""")
            if started!='ready':
                raise SystemExit('Resident did not start, task result='+started)
            peer=sp.Popen([pair.PEER,'--resident'],stdout=sp.PIPE,bufsize=0)
        else:
            peer=sp.Popen([pair.PEER,'--file-to-'+dest,seed],stdin=sp.PIPE,stdout=sp.PIPE,text=True)
        def line(label):
            if resident:
                end=time.monotonic()+(90 if manual else 24)
                while time.monotonic()<end and select.select([peer.stdout],[],[],max(0,end-time.monotonic()))[0]:
                    raw=peer.stdout.readline()
                    if not raw:break
                    if raw.startswith((b'W3 ',b'W7 ',b'W3 ready hotkey=',b'W3 mac grants=',b'W6 negotiated mode=',b'W6 link stopped',b'W6 reconnect reason=',b'W6 route ',b'W6 data aligned',b'W4 connected mode=')):
                        print(raw.decode().strip(),flush=True)
                    if raw.startswith(b'W7 paste requested') and label!='W7 paste requested':
                        raise SystemExit('Unexpected file transfer')
                    if raw.startswith(label.encode()):
                        print('observed '+label,flush=True)
                        return
                raise SystemExit('Missing '+label)
            if not select.select([peer.stdout],[],[],30)[0] or not peer.stdout.readline().startswith(label):
                raise SystemExit('Mac preparation refused')
        if resident:
            line('W7 ready')
            if dest=='keys':
                if hotplug:
                    previous=bridge_id()
                    if previous is None:raise SystemExit('No baseline device')
                    print('USB connected before physical test',previous,'pid',peer.pid,flush=True)
                    until=time.monotonic()+80
                    removed=False
                    while time.monotonic()<until:
                        now=bridge_id()
                        if not now and not removed:
                            removed=True
                            print('USB removal observed',flush=True)
                        if removed and now and now[0]==previous[0] and now[1]!=previous[1]:
                            print('USB reappeared',now,'pid',peer.pid,flush=True)
                            break
                        time.sleep(0.35)
                    else:raise SystemExit('No confirmed device change')
                    line('W6 reconnect reason=')
                    line('W7 ready')
                    # A second disappearance after a successful login was seen previously.
                    until=time.monotonic()+35
                    while time.monotonic()<until:
                        if bridge_id()!=now or peer.poll() is not None:
                            raise SystemExit('Unexpected second removal')
                        if select.select([peer.stdout],[],[],0.4)[0]:
                            if peer.stdout.readline().startswith((b'W6 link stopped',b'W6 reconnect')):
                                raise SystemExit('Unexpected relogin')
                    print('USB stable 35 seconds',flush=True)
                if reopen:
                    remote("New-Item -ItemType File -Path 'W5-"+seed+".reopen' | Out-Null")
                    line("W6 reconnect reason=")
                    line("W7 ready")
                    if remote("if(Test-Path 'W5-"+seed+".reopened'){'ok'}")!='ok':
                        raise SystemExit("Unexpected reconnect")
                if manual:print("W6 physical F1 ready",flush=True)
                else:mac(peer.pid,'switch')
                line('W3 controlling Windows')
                if not manual:mac(peer.pid,'switch')
                line('W3 returned to Mac')
            else:
                if dest=='mac':
                    for kind,number in [('text',1),('image',2)]:
                        mac(peer.pid,kind+'Out')
                        mac(peer.pid,'directSwitch')
                        line('W7 completed kind='+str(number))
                        line('W3 controlling Windows')
                        if remote(rf'''
for($i=0;$i -lt 80;$i++){{
 if(Test-Path 'W5-{seed}.{kind}'){{'verified';exit 0}}
 if(Test-Path 'W5-{seed}.result'){{break}}
 Start-Sleep -Milliseconds 100
}}
''')!='verified':
                            raise SystemExit('Explorer '+kind+' read failed')
                        if kind=='image':
                            info=remote(f"Get-Content 'W5-{seed}.format'")
                            if pair.re.fullmatch(r'[A-Za-z0-9= -]{1,100}',info):print(info)
                        mac(peer.pid,'directSwitch')
                        line('W7 completed kind='+str(number))
                        mac(peer.pid,kind+'In')
                        print('PASS W7 desktop both directions '+kind)
                if dest=='win':
                    mac(peer.pid,'copy')
                mac(peer.pid,'directSwitch')
                if dest=='win':
                    line('W7 offer only')
                line('W3 controlling Windows')
                time.sleep(0.5)
                while select.select([peer.stdout],[],[],0)[0]:
                    early=peer.stdout.readline()
                    if not early or early.startswith((b'W7 paste requested',b'W7 completed',b'W6 reconnect')):
                        raise SystemExit('Premature transfer or restart')
                remote(f"New-Item -ItemType File -Path 'W5-{seed}.act' | Out-Null")
                if dest=='win':
                    line('W7 paste requested')
                    mac(peer.pid,'motion')
                if remote(rf"""
for($i=0;$i -lt 150;$i++){{
 if(Test-Path 'W5-{seed}.acted'){{'acted';exit 0}}
 if(Test-Path 'W5-{seed}.result'){{break}}
 Start-Sleep -Milliseconds 200
}}
""")!='acted':
                    raise SystemExit('Explorer gesture failed')
                if dest=='mac':
                    mac(peer.pid,'directSwitch')
                    line('W7 offer only')
                    try:
                        mac(peer.pid,'directPaste')
                    except sp.CalledProcessError:
                        while select.select([peer.stdout],[],[],0)[0]:
                            diag=peer.stdout.readline()
                            if not diag:break
                            if diag.startswith((b'W7 ',b'W6 reconnect')):print(diag.decode().strip())
                        raise
                    line('W7 paste requested')
                line('W7 completed kind=4')
                if dest=='win':
                    observed=remote(f"Get-Content 'W5-{seed}.hid'")
                    print('Windows HID during copy:',observed if observed in ('both','mouse','control','none') else 'unknown')
                    if observed!='both':raise SystemExit('HID observation incomplete')
            mac(peer.pid,'quit')
            if peer.wait(timeout=15):raise SystemExit('Mac exit failed')
            remote("New-Item -ItemType File -Path 'W5-"+seed+".sent' | Out-Null")
        else:
            if dest=='win':
                line('FINDER_COPY_READY')
                mac(peer.pid,'copy')
                line('Selected file confirmation pending')
            mac(peer.pid,'consent')
            line('W5 local consent')
            if remote(rf"""
for($i=0;$i -lt 100;$i++){{
    if(Test-Path 'W5-{seed}.result'){{'early';exit 0}}
    if(Test-Path 'W5-{seed}.ready'){{
        $p=@(Get-CimInstance Win32_Process -Filter "Name='NativeKM.exe'" | Where-Object {{
            $_.SessionId -ne 0 -and $_.ExecutablePath -eq "$pwd\NativeKM.exe" -and
            $_.CommandLine.EndsWith('--file-to-{dest} {seed}')
        }})
        if($p.Count -ne 1){{exit 9}}
        New-Item -ItemType File -Path 'W5-{seed}.go' | Out-Null
        'go';exit 0
    }}
    Start-Sleep -Milliseconds 200
}}""")!='go':
                raise SystemExit('Windows preparation refused')
            out,_=peer.communicate('go\n',timeout=45)
            if peer.returncode or 'PASS W5 mac name size sha256 logout' not in out:
                raise SystemExit('USB transfer incomplete')
        if dest=='mac' and not resident:
            mac(peer.pid,'paste')
        if dest!='keys':mac(peer.pid,'verify')
        result=remote(rf"""
for($i=0;$i -lt 320;$i++){{
    if((Test-Path 'W5-{seed}.result') -and (Get-ScheduledTask -TaskName $tn).State -ne 'Running'){{break}}
    Start-Sleep -Milliseconds 250
}}
if((Get-ScheduledTaskInfo -TaskName $tn).LastTaskResult -eq 0 -and (Get-Content 'W5-{seed}.result') -eq 'ok'){{'verified'}}
""")
        if result!='verified':
            raise SystemExit('Explorer verification incomplete')
        print('PASS W7 F1 lease and return' if dest=='keys' else 'PASS Finder Explorer USB disk name size SHA256 destination='+dest,flush=True)
    finally:
        if peer and peer.poll() is None:
            if resident:
                try:
                    mac(peer.pid,'quit')
                    peer.wait(timeout=12)
                except (sp.SubprocessError,OSError):
                    pass
            if peer.poll() is None:
                peer.terminate()
                peer.wait(timeout=5)
        if resident:
            remote(rf"""
if(Test-Path 'W5-{seed}.pid'){{
    $n=[int](Get-Content 'W5-{seed}.pid' -TotalCount 1)
    $p=Get-CimInstance Win32_Process -Filter "ProcessId=$n"
    if($p -and $p.ExecutablePath -eq "$pwd\NativeKM.exe" -and $p.CommandLine.EndsWith('--resident')){{
        $parent=Get-CimInstance Win32_Process -Filter "ProcessId=$($p.ParentProcessId)"
        if($parent.ExecutablePath -eq $binary -and $parent.CommandLine.EndsWith('{args}')){{Stop-Process -Id $n}}
    }}
}}
""")
        cleanup=remote(rf"""
$t=Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
if($t){{
    if($t.Actions.Count -ne 1 -or $t.Actions[0].Execute -ne $binary -or $t.Actions[0].Arguments -ne '{args}'){{exit 11}}
    if($t.State -eq 'Running'){{Stop-ScheduledTask -TaskName $tn}}
    Unregister-ScheduledTask -TaskName $tn -Confirm:$false
}}
Get-CimInstance Win32_Process -Filter "Name='NativeKM.exe'" | Where-Object {{
    $_.ExecutablePath -eq "$pwd\NativeKM.exe" -and $_.CommandLine.EndsWith('--file-to-{dest} {seed}') -and $_.SessionId -ne 0
}} | ForEach-Object {{Stop-Process -Id $_.ProcessId -ErrorAction Stop}}
if(Get-ScheduledTask | Where-Object TaskName -eq $tn){{exit 12}}
if(Test-Path 'W5-{seed}.route'){{
    Get-Content 'W5-{seed}.route' -TotalCount 48 | Where-Object {{$_ -match '^W6 windows (route=[0-3] seq=[0-9]+|stopped stage=[a-zA-Z]+ pulses=[0-9]+ reason=[a-zA-Z0-9]+ error=[0-9]+)$'}}
}}
if(Test-Path 'W5-{seed}.result'){{
    $r=Get-Content 'W5-{seed}.result' -TotalCount 1
    if($r -match '^[A-Za-z]{{1,24}}$'){{"stage=$r"}}
}}
'removed'""")
        print(cleanup,flush=True)
        if not cleanup.endswith('removed'):
            raise SystemExit('Task removal unverified')


if __name__=='__main__':
    hotplug=sys.argv[1:]==['--resident','--hotplug-f1']
    reopen=sys.argv[1:]==['--resident','--reconnect-f1']
    if reopen or hotplug:sys.argv[2]='--physical-f1'
    manual='--physical-f1' in sys.argv[1:]
    if manual:sys.argv[sys.argv.index('--physical-f1')]='--f1-test'
    resident='--resident' in sys.argv[1:]
    if resident:sys.argv.remove('--resident')
    if resident and sys.argv[1:]==['--f1-test']:sys.argv=['desktop_accept.py','--f1-test','keys']
    elif sys.argv[1:] not in (['build'],['--replace-with-synthetic','win'],['--replace-with-synthetic','mac']):
        raise SystemExit('Requires explicit W5 desktop authorization')
    os.umask(0o077)
    pair.guard()
    with (pair.BASE.parents[2]/'KMLink-Reconnect.command').open('r+') as lock:
        fcntl.lockf(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        name,exe=pair.existing()
        try:
            probe=build(name,exe)
            if sys.argv[1]!='build':
                test(name,exe,probe,sys.argv[2],resident,manual,reopen,hotplug)
        except sp.CalledProcessError as e:
            if e.stdout and 'error CS' in e.stdout: print(e.stdout[:800])
            raise SystemExit(f'Probe failed rc={e.returncode}')
