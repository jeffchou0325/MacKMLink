"""Mac coordinator. Never changes remote services, drivers or vendor processes."""
import datetime
import hashlib
import os
from pathlib import Path
import secrets
import struct
import subprocess as sp
import sys
import tempfile
import time
import select
import signal
import re
import fcntl

BASE = Path(__file__).resolve().parent
HOST = 'darkroom-win'
PS = Path.home()/'.local/bin/darkroom-ps'
ENV = dict(os.environ, DARKROOM_HOST=HOST)
FILES = ['main.cpp','ShellCallerTests.cpp','usb.hpp','session.hpp','wire.hpp','lifecycle.hpp','switch.hpp','caps.hpp','clipwire.hpp','clipboard.hpp','cliplink.hpp','filelink.hpp','tree_source.hpp','tree_receive.hpp','resident.hpp','direct.hpp','shell_move.hpp','paste_menu.hpp','folders.hpp','shell_clipboard.hpp','shell_transfer.hpp','shell_gate.hpp','shell_progress.hpp','virtual_file.hpp','virtual_file_tests.hpp','login.hpp','login_default.hpp','vendor_login.hpp','NativeKM.rc','.build/NativeKM.ico','build.cmd']
SCP = ['scp','-q','-o','BatchMode=yes','-o','ConnectTimeout=6']
REMOTE = 'NativeKM-W1'
PEER = BASE/'.build/peer'
MAC_FILES = [PEER, BASE/"MacApp/icon.swift", BASE/'Resident.swift', BASE/'Direct.swift', BASE/'BatchLink.swift', BASE/'FinderAccess.swift', BASE/'FolderBrowser.swift', BASE/'FinderService.swift', BASE/'MacApp/Info.plist', BASE/'ReconnectTests.swift', BASE/'Login.swift', BASE/'FileLink.swift',
             *(BASE/'../../Bridge/Continuous'/f for f in ['FinderCopy.swift','SelectedFile.swift','FileFrameGuard.swift']), BASE/'ClipWire.swift', BASE/'ClipBoard.swift', BASE/'ClipLink.swift',
             *(BASE/'../../Bridge'/f for f in ['ImageClipboard/Bitmap.swift','ImageClipboard/ImageWire.swift',
                                            'Continuous/MacTextPort.swift','Continuous/MacScreenshot.swift']), BASE/'main.swift', BASE/'Simulation.swift', BASE/'Lifecycle.swift', BASE/'SwitchState.swift', BASE/'CapsGesture.swift', BASE/'SwitchInput.swift', BASE/'SwitchBridge.h', BASE/'../../USB.h', BASE/'build-mac.sh',
             BASE/'../../Bridge/BridgeWire.swift', BASE/'../../Bridge/TextClipboard/PlainText.swift',
             *(BASE/'../../Bridge/Heartbeat'/f for f in ['USBTransport.swift','Trial.swift','Interface.h'])]


def guard():
    now = datetime.datetime.now()
    if now.weekday() < 5 and 9 <= now.hour < 19:
        raise SystemExit('Windows host outside permitted time')
    if now.weekday() < 5 and now.hour == 8 and now.minute >= 45:
        raise SystemExit('Insufficient time before 09:00')
    state = Path.home()/'.local/state/darkroom-check'
    if (state/'last-pass').read_text().strip() != now.date().isoformat() or not any(
        now.date().isoformat() in line and 'PASS:' in line
        for line in (state/'check.log').read_text().splitlines()[-2:]):
        raise SystemExit('Need current isolation PASS first')


def run(cmd, **kwargs):
    return sp.run(cmd, check=True, timeout=180, **kwargs)


def powershell(body):
    guard()
    return run([PS],input="$ErrorActionPreference='Stop'\n"+body+'\n',
               text=True,env=ENV,stdout=sp.PIPE).stdout.strip()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def remote_dir(folder):
    return f'Set-Location -LiteralPath "$HOME\\{folder}"\n'


def sources():
    return [digest(BASE/f) for f in FILES]+[digest(f) for f in MAC_FILES]


def windows_icon():
    """Pack the Mac artwork as PNG-backed Win32 icon resources."""
    with tempfile.TemporaryDirectory(dir=BASE/'.build') as folder:
        root = Path(folder)
        iconset = root/'NativeKM.iconset'
        iconset.mkdir()
        run(['swiftc', '-module-cache-path', BASE/'.build/swift-cache',
             BASE/'MacApp/icon.swift', '-o', root/'draw'])
        run([root/'draw'], cwd=root)
        images = [(n, (iconset/f'icon_{name}.png').read_bytes()) for n,name in
                  [(16,'16x16'), (32,'32x32'), (64,'32x32@2x'), (128,'128x128'), (256,'256x256')]]
        directory = bytearray(struct.pack('<HHH', 0, 1, len(images)))
        offset = 6 + 16*len(images)
        for side, png in images:
            if png[1:4] != b'PNG' or struct.unpack('>II', png[16:24]) != (side, side):
                raise SystemExit('Unexpected icon dimensions')
            directory += struct.pack('<BBBBHHII', side%256, side%256, 0, 0, 1, 32, len(png), offset)
            offset += len(png)
        icon = root/'NativeKM.ico'
        icon.write_bytes(directory + b''.join(data for _,data in images))
        icon.replace(BASE/'.build/NativeKM.ico')


def build():
    guard()
    run([BASE/'build-mac.sh'])
    windows_icon()
    name = REMOTE+'/run-'+secrets.token_hex(6)
    if powershell(f'New-Item -ItemType Directory -Path "$HOME/{name}" | Out-Null; "created"') != 'created':
        raise SystemExit('No private work directory')
    guard()
    run(SCP+[BASE/f for f in FILES]+[HOST+':'+name+'/'])
    # A compact manifest keeps all hashes in the same checked invocation
    # within darkroom-ps's encoded command length limit.
    manifest = ';'.join(f"'{Path(f).name}'='{digest(BASE/f)}'" for f in FILES)
    out = powershell(remote_dir(name)+"$files=@{"+manifest+"}\n"+r'''
foreach($k in $files.Keys){if((Get-FileHash -LiteralPath $k).Hash -ne $files[$k]){exit 8}}
& .\build.cmd
if ($LASTEXITCODE) {exit $LASTEXITCODE}
(Get-FileHash .\NativeKM.exe).Hash''')
    print(out,flush=True)
    if not all(x in out for x in ('PASS Windows standalone conflict','PASS Windows resident batch receive','PASS Windows tree manifest','PASS two validated elevation retries','PASS one validated elevation retry','PASS elevation replay: PEPDA preDuplicate vs PEA external abort','PASS IFileOperation first HRESULT','PASS IFileOperation same-volume move','PASS wire and fail-stop transport','PASS descriptors','PASS W4 windows bounds','PASS W5 windows metadata','PASS W6 embedded icon','PASS shell virtual file metadata','PASS resident shell owner','PASS separate Explorer policy','PASS hidden dialog progress','PASS early dialog baseline','PASS tray registration actions','PASS console-free menu launch','PASS file menu verbs','PASS COM cross-process caller identity')):
        raise SystemExit('Windows build/test failed')
    exe = out.splitlines()[-1]
    if len(exe)!=64 or any(c not in '0123456789ABCDEF' for c in exe):
        raise SystemExit('Missing build hash')
    (BASE/'.build/pair').write_text(' '.join([name,exe]+sources()))
    return name,exe


def existing():
    name,exe,*hashes=(BASE/'.build/pair').read_text().split()
    if not re.fullmatch('NativeKM-W1/run-[0-9a-f]{12}',name) or not re.fullmatch('[A-F0-9]{64}',exe):
        raise SystemExit('Bad work directory')
    if hashes!=sources():
        raise SystemExit('Rebuild changed inputs')
    return name,exe


def checked(name,exe):
    return remote_dir(name)+f"if ((Get-FileHash NativeKM.exe).Hash -ne '{exe}') {{exit 8}}\n"


def vectors(name,exe,seed):
    # Only generated interoperability samples use SCP. The live path sends no files.
    with tempfile.TemporaryDirectory(dir=BASE/'.build') as folder:
        path=Path(folder)
        run([PEER,'--generate',seed],cwd=path)
        sub=name+'/vec-'+seed
        if powershell(f'New-Item -ItemType Directory "$HOME/{sub}" | Out-Null; "created"')!='created':
            raise SystemExit('Vector directory refused')
        guard()
        run(SCP+[path/'mac.bin',HOST+':'+sub+'/'])
        result=powershell(checked(name,exe)+f'cd vec-{seed}\n& ..\\NativeKM.exe --vectors {seed} | Out-Host\nexit $LASTEXITCODE')
        if result!='PASS windows synthetic frames=3':
            raise SystemExit('Vector test failed')
        print(result)
        guard()
        run(SCP+[HOST+':'+sub+'/win.bin',path/'win.bin'])
        run([PEER,'--verify',seed],cwd=path)
        # Wrong round must be rejected by the real Swift reader.
        wrong=f'{(int(seed,16)%0xffffffff)+1:08x}'
        if sp.run([PEER,'--verify',wrong],cwd=path,stdout=sp.PIPE,timeout=5).returncode!=1:
            raise SystemExit('Stale response accepted')
        print('PASS bidirectional batch frames, manifest and per-file digests')
        print('PASS rejected stale round (SCP synthetic only)')


class LostHeartbeat(Exception):
    pass


def drop_mac_after_login(seed):
    """Fault injection only: terminate the exact child we just launched, not a named process."""
    with sp.Popen([PEER,'--session',seed],stdout=sp.PIPE,bufsize=0) as child:
        try:
            until=time.monotonic()+12
            lines=b''
            while b'W2 mac login=confirmed' not in lines.splitlines():
                left=until-time.monotonic()
                if left<=0 or not select.select([child.stdout],[],[],left)[0]:
                    raise SystemExit('Mac did not log in before fault injection')
                chunk=os.read(child.stdout.fileno(),4096)
                if not chunk or len(lines)>16384:
                    raise SystemExit('Mac exited before fault injection')
                lines+=chunk
            print(lines.decode(errors='replace'),flush=True)
            time.sleep(1.05)
            if child.poll() is not None:
                raise SystemExit('Mac exited before planned disconnect')
            child.terminate()
            child.wait(timeout=3)
            print('W2 stopped own Mac child after login',flush=True)
            return child.returncode
        finally:
            if child.poll() is None:
                child.kill()


def check_session(mode,local_rc,remote_rc,output):
    logged_in='W2 windows login=confirmed' in output.splitlines()
    remote_timeout=remote_rc==21 and 'FAIL transferTimeout error=258' in output.splitlines()
    if mode=='drop':
        if not (logged_in and remote_rc==20 and local_rc==21 and
                'FAIL plannedDisconnect error=0' in output.splitlines()):
            raise SystemExit('Windows fault did not produce the expected timeout')
        raise LostHeartbeat()
    if mode=='drop-mac':
        if not (logged_in and remote_timeout and local_rc==-signal.SIGTERM):
            raise SystemExit('Mac fault did not produce the expected timeout')
        raise LostHeartbeat()
    # Only retry heartbeat loss in an established session. Refuse protocol,
    # device identity, vendor takeover, deployment and SSH errors.
    if logged_in and remote_timeout and local_rc in (21,-signal.SIGTERM,-signal.SIGKILL):
        raise LostHeartbeat()
    ticks=1500 if mode=='soak' else 10
    ack=f'PASS W2 windows logout=confirmed pulses={ticks} '
    if not logged_in or local_rc or remote_rc or not any(line.startswith(ack) for line in output.splitlines()):
        raise SystemExit('W2 exchange failed')


def usb(name,exe,seed,mode='peer'):
    guard()
    if sp.run(['pgrep','-ix','U3MacKMLink|GoBridgeDemonU3|U3MacKMLinkShell|Heartbeat30'],
              stdout=sp.DEVNULL).returncode!=1:
        raise SystemExit('Mac USB owner active or unknown')
    remote_mode='session' if mode=='drop-mac' else mode
    cmd="$ErrorActionPreference='Stop'\n"+checked(name,exe)+f'& .\\NativeKM.exe --{remote_mode} {seed} | Out-Host\nexit $LASTEXITCODE\n'
    # Wait for the selected Windows build to actually own and validate its endpoints.
    # No bytes from either USB pipe are carried on the control connection.
    with sp.Popen([PS],env=ENV,stdin=sp.PIPE,stdout=sp.PIPE,bufsize=0) as proc:
        try:
            proc.stdin.write(cmd.encode())
            proc.stdin.close()
            ready_by=time.monotonic()+15
            received=b''
            while b'READY NativeKM USB' not in received.splitlines():
                left=ready_by-time.monotonic()
                if left<=0 or not select.select([proc.stdout],[],[],left)[0]:
                    raise SystemExit('Timed out waiting for Windows readiness')
                chunk=os.read(proc.stdout.fileno(),4096)
                if not chunk or len(received)>16384:
                    print(received.decode(errors='replace'))
                    raise SystemExit('No Windows readiness')
                received+=chunk
            if proc.poll() is not None or b'FAIL ' in received:
                raise SystemExit('Remote exited before Mac start')
            if mode=='drop-mac':
                local_rc=drop_mac_after_login(seed)
            else:
                local_mode='--'+mode if mode.startswith('file-') or mode=='direct-test' else {'resident-test':'--resident-test','clip-test':'--clip-test','switch':'--switch','switch-test':'--switch-test','switch-guard':'--switch-guard','peer':'--usb','session':'--session','soak':'--soak','drop':'--session'}[mode]
                local_rc=sp.run([PEER,local_mode,seed],timeout=480 if mode.startswith('file-') or mode=='resident-test' else 660 if mode=='soak' else 220 if mode=='switch' else 45).returncode
            proc.stdin=None
            tail,_=proc.communicate(timeout=18)
            result=(received+tail).decode(errors='replace')
            print(result)
            if mode.startswith('file-'):
                expected='synchronized' if mode=='file-resync' else 'interrupted cleanup' if mode.endswith('drop') else 'name size sha256 logout'
                if local_rc or proc.returncode or 'PASS W5 windows '+expected not in result.splitlines():
                    raise SystemExit('W5 transfer or cleanup failed')
                return
            if mode=='direct-test':
                if local_rc or proc.returncode or 'PASS W7 windows direct' not in result.splitlines():
                    raise SystemExit('Direct paste failed')
                return
            if mode=='resident-test':
                if local_rc or proc.returncode or 'PASS W6 windows cycles=4 files=2' not in result.splitlines():
                    raise SystemExit('Resident test failed')
                return
            if mode=='clip-test':
                if local_rc or proc.returncode or 'PASS W4 windows logout=confirmed sent=2 applied=2 conflicts=3 skipped=0' not in result.splitlines():
                    raise SystemExit('W4 isolated sync failed')
                return
            if mode.startswith('switch'):
                if local_rc or proc.returncode or 'PASS W3 windows logout=confirmed ' not in result:
                    raise SystemExit('W3 switch session failed')
                return
            if mode!='peer':
                check_session(mode,local_rc,proc.returncode,result)
                return
            if local_rc or proc.returncode or 'PASS windows USB frames=3 heartbeat=2' not in result.splitlines():
                raise SystemExit('USB exchange failed')
        finally:
            if proc.poll() is None:
                proc.kill()


def lifecycle(name,exe,mode):
    seen=set()
    for attempt in range(3):
        seed=f'{secrets.randbelow(0xffffffff)+1:08x}'
        if seed in seen:
            raise SystemExit('Duplicate session id')
        seen.add(seed)
        test='soak' if mode=='soak' else 'session'
        if attempt==0 and mode in ('reconnect','reconnect-mac'):
            test='drop' if mode=='reconnect' else 'drop-mac'
        try:
            usb(name,exe,seed,test)
            print(f'PASS W2 {mode} reconnects={attempt}',flush=True)
            return
        except LostHeartbeat:
            if attempt==2:
                raise SystemExit('Reconnect limit reached')
            print(f'W2 timeout, interfaces released, new session in {attempt+1}s',flush=True)
            time.sleep(attempt+1)


def prepare_desktop(name,exe,seed):
    # SSH runs in Session 0. The user launches the peer on the physical console.
    # A one-shot launcher needs no service, scheduled task or system setting.
    if powershell(checked(name,exe)+r'& .\NativeKM.exe --console')!='physicalConsoleReady=1':
        raise SystemExit('Windows physical console not ready')
    if sp.run(['pgrep','-ix','U3MacKMLink|GoBridgeDemonU3|U3MacKMLinkShell|Heartbeat30'],
              stdout=sp.DEVNULL).returncode!=1:
        raise SystemExit('Mac USB owner active or unknown')
    leaf=name.split('/')[1]
    script=f'W4-{seed}.cmd'
    status=f'W4-{seed}.done'
    # No clipboard data is returned through SSH. Only process readiness and exit status.
    launcher=rf"""@echo off
setlocal
cd /d "%~dp0{leaf}" || exit /b 1
if exist "{status}" exit /b 1
if exist "W4-{seed}.go" exit /b 1
title NativeKM W4 - waiting for Mac
echo Waiting for Mac. Tell your Mac that W4 is ready. No clipboard access yet.
> "W4-{seed}.ready" echo ready
for /L %%i in (1,1,600) do (
    if exist "W4-{seed}.go" goto connect
    "%SystemRoot%\System32\timeout.exe" /t 1 /nobreak >nul
)
exit /b 1
:connect
title NativeKM W4 - keep this window open
echo NativeKM W4. Start or pause on the Mac. Close the Mac panel to disconnect.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "if ((Get-FileHash -LiteralPath '.\NativeKM.exe').Hash -ne '{exe}') {{exit 1}}"
if errorlevel 1 exit /b 1
".\NativeKM.exe" --clipboard {seed}
> "{status}" echo %errorlevel%
"""
    from base64 import b64encode
    raw=b64encode(launcher.replace('\n','\r\n').encode('ascii')).decode()
    created=powershell(checked(name,exe)+rf"""
$f=[IO.File]::Open("$HOME\{REMOTE}\{script}",'CreateNew','Write','None')
try {{$data=[Convert]::FromBase64String('{raw}');$f.Write($data,0,$data.Length)}} finally {{$f.Dispose()}}
'created'""")
    if created!='created':
        raise SystemExit('Launcher not created')
    print('W4 Windows launch: %USERPROFILE%\\'+REMOTE+'\\'+script,flush=True)
    (BASE/'.build/desktop').write_text(name+' '+seed)


def desktop(name,exe):
    path=BASE/'.build/desktop'
    if not path.is_file():
        raise SystemExit('Run prepare-clipboard first')
    saved,seed=path.read_text().split()
    if saved!=name or not re.fullmatch('[0-9a-f]{8}',seed):
        raise SystemExit('Desktop launcher belongs to another build')
    if sp.run(['pgrep','-ix','U3MacKMLink|GoBridgeDemonU3|U3MacKMLinkShell|Heartbeat30'],
              stdout=sp.DEVNULL).returncode!=1:
        raise SystemExit('Mac USB owner active or unknown')
    status=f'W4-{seed}.done'
    ready=powershell(checked(name,exe)+rf"""
if(!(Test-Path -LiteralPath 'W4-{seed}.ready')){{'notReady';exit 0}}
if((& .\NativeKM.exe --console) -ne 'physicalConsoleReady=1'){{'locked';exit 0}}
New-Item -ItemType File -Path 'W4-{seed}.go' | Out-Null
$until=(Get-Date).AddSeconds(15)
while ((Get-Date) -lt $until) {{
    if (Test-Path -LiteralPath '{status}') {{'closed';exit 0}}
    $p=@(Get-CimInstance Win32_Process -Filter "Name='NativeKM.exe'" | Where-Object {{
        $_.SessionId -ne 0 -and $_.ExecutablePath -eq "$pwd\NativeKM.exe" -and
        $_.CommandLine.EndsWith('--clipboard {seed}')
    }})
    if($p.Count -eq 1) {{'interactive';exit 0}}
    Start-Sleep -Milliseconds 200
}}
'waiting'""")
    if ready!='interactive':
        raise SystemExit('No interactive desktop peer')
    guard()
    local=sp.run([PEER,'--clipboard',seed],timeout=635)
    result=powershell(checked(name,exe)+rf"""
for($i=0;$i -lt 60;$i++){{
    if(Test-Path -LiteralPath '{status}') {{
        if((Get-Content -LiteralPath '{status}' -TotalCount 1) -eq '0'){{'ok'}}else{{'peerFailed'}}
        exit 0
    }}
    Start-Sleep -Milliseconds 200
}}
'unknown'""")
    if local.returncode or result!='ok':
        raise SystemExit('Desktop sync ended without both confirmations')
    print('PASS W4 desktop both peers exited cleanly')


def file_sessions(name,exe,mode):
    used=set()
    for reverse in (False,True):
        steps=['file-back' if reverse else 'file-test']
        if mode=='file-large':
            steps=['file-backlarge' if reverse else 'file-large']
        elif mode=='file-stress':
            steps=['file-backstress' if reverse else 'file-stress']
        elif mode=='file-recover':
            steps.insert(0,'file-backdrop' if reverse else 'file-drop')
        for step in steps:
            seed=f'{secrets.randbelow(0xffffffff)+1:08x}'
            if seed in used:
                raise SystemExit('Duplicate W5 session')
            used.add(seed)
            print('W5',step,'Windows -> Mac' if reverse else 'Mac -> Windows',flush=True)
            usb(name,exe,seed,step)


def main():
    if len(sys.argv)!=2 or sys.argv[1] not in ('direct-test','resident-test','file-resync','file-stress','file-test','file-large','file-recover','build','vectors','inspect','open-check','usb','regress','session','soak','reconnect','reconnect-mac','caps','console','board-test','prepare-clipboard','clipboard','clip-test','switch-test','switch-guard','switch'):
        raise SystemExit('pair.py direct-test|resident-test|file-resync|file-stress|file-test|file-large|file-recover|build|vectors|inspect|open-check|usb|regress|session|soak|reconnect|reconnect-mac|caps|console|board-test|prepare-clipboard|clipboard|clip-test|switch-test|switch-guard|switch')
    os.umask(0o077)
    guard()
    mode=sys.argv[1]
    with (BASE.parents[2]/'KMLink-Reconnect.command').open('r+') as lock:
        fcntl.lockf(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        name,exe=build() if mode=='build' else existing()
        seed=f'{secrets.randbelow(0xffffffff)+1:08x}'
        if mode in ('build','vectors'):
            vectors(name,exe,seed)
        elif mode=='file-resync':
            usb(name,exe,seed,mode)
        elif mode.startswith('file-'):
            file_sessions(name,exe,mode)
        elif mode=='prepare-clipboard':
            prepare_desktop(name,exe,seed)
        elif mode=='clipboard':
            desktop(name,exe)
        elif mode in ('direct-test','resident-test','clip-test','switch-test','switch-guard','switch'):
            usb(name,exe,seed,mode)
        elif mode in ('session','soak','reconnect','reconnect-mac'):
            lifecycle(name,exe,mode)
        elif mode in ('usb','regress'):
            rounds=5 if mode=='regress' else 1
            for i in range(rounds):
                print(f'USB round {i+1}/{rounds}',flush=True)
                usb(name,exe,f'{secrets.randbelow(0xffffffff)+1:08x}')
            print(f'PASS USB rounds={rounds} framesEachWay={3*rounds} heartbeatsEachWay={2*rounds}')
        else:
            print(powershell(checked(name,exe)+f'& .\\NativeKM.exe --{mode} | Out-Host\nexit $LASTEXITCODE'))


if __name__=='__main__':
    try:
        main()
    except sp.CalledProcessError as error:
        if error.stdout: print(error.stdout)
        raise SystemExit(f'Child failed rc={error.returncode}')
