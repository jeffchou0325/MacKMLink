"""Update the existing darkroom-win installation without writing its shortcut."""
import re
import time

import pair


DEST = r"""
if ($env:USERNAME -ne 'DarkRoom') {throw 'Unexpected user'}
$d="$env:LOCALAPPDATA\NativeKM"
$f="$d\NativeKM.exe"
$l=Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'NativeKM.lnk'
foreach($p in $d,$f,$l) {
 if ((Get-Item -LiteralPath $p).Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Linked path'}
}
function sha($p) { (Get-FileHash -LiteralPath $p).Hash }
"""
CHECK = DEST + r"""
$s=(New-Object -ComObject WScript.Shell).CreateShortcut($l)
if ($s.TargetPath -ne $f -or $s.Arguments -or ($s.IconLocation -and $s.IconLocation -ne ',0')) {
 throw 'Unexpected shortcut'
}
sha $f
sha $l
"""
SWAP = r"""
if ((sha $l) -ne $link -or (sha $f) -ne $old) {throw 'Destination changed'}
if (Get-Process NativeKM -ErrorAction SilentlyContinue | Where-Object {$_.Path -eq $f}) {
 'busy'
 exit 0
}
$tmp=$f+'.'+[guid]::NewGuid().ToString('N')
$bak=$tmp+'.bak'
[IO.File]::Copy((Resolve-Path .\NativeKM.exe).Path,$tmp)
try {
 if ((sha $tmp) -ne $new -or (sha $f) -ne $old -or (sha $l) -ne $link) {throw 'Changed before swap'}
 [IO.File]::Replace($tmp,$f,$bak)
 try {
  if ((sha $f) -ne $new -or (sha $bak) -ne $old -or (sha $l) -ne $link) {throw 'Verification failed'}
  # Notify the desktop of the new target icon without rewriting the shortcut.
  [IO.File]::SetLastWriteTimeUtc($l,[DateTime]::UtcNow)
  if ((sha $l) -ne $link) {throw 'Shortcut changed during refresh'}
 } catch {
  [IO.File]::Replace($bak,$f,$tmp)
  throw
 }
 'updated'
} finally {
 if ([IO.File]::Exists($tmp)) {[IO.File]::Delete($tmp)}
}
"""


def update(builds, name, exe):
    state = pair.powershell(CHECK).splitlines()
    if len(state) != 2 or not all(re.fullmatch('[0-9A-F]{64}', h) for h in [*state, exe]):
        raise SystemExit('Invalid Windows deployment state')
    old, link = state
    if old == exe:
        print('darkroom-win already current')
        return
    prior = [builds/'Windows/NativeKM.exe', *(builds/'Archive').glob('*/Windows/NativeKM.exe'),
             *(builds/'Archive/6.0').glob('*/Windows/NativeKM.exe')]
    if not any(path.is_file() and path.resolve() == path.absolute() and
               pair.digest(path).upper() == old for path in prior):
        raise SystemExit('Refusing to replace an unknown NativeKM.exe')
    script = (pair.checked(name, exe) + DEST +
              f"$old='{old}';$link='{link}';$new='{exe}'\n" + SWAP)
    while True:
        result = pair.powershell(script)
        if result == 'updated':
            print('darkroom-win verified, shortcut unchanged:', exe[:10])
            return
        if result != 'busy':
            raise SystemExit('Unconfirmed Windows deployment')
        print('Waiting for NativeKM to exit on darkroom-win. Ctrl+C cancels packaging.', flush=True)
        time.sleep(5)
