"""Collect the current verified binaries, never install or enable login."""
import os
import shutil
import fcntl
import tempfile
import zipfile
from pathlib import Path
import pair

BUILDS = pair.BASE.parents[2] / 'Builds'
MAC = ('Mac/NativeKM', 'Mac/NativeKM.command')
WINDOWS = ('Windows/NativeKM.exe',)


def archive(root, label):
    """Create portable kits or validate an existing archive from an earlier build."""
    for suffix, members in [('Mac', MAC), ('Windows', WINDOWS), ('Both', MAC + WINDOWS)]:
        path = root / f'{label}-{suffix}.zip'
        if not path.exists():
            with zipfile.ZipFile(path, 'x', zipfile.ZIP_DEFLATED) as out:
                for member in members:
                    out.write(root/member, member)
        with zipfile.ZipFile(path) as check:
            if sorted(check.namelist()) != sorted(members):
                raise SystemExit('Unexpected ZIP members')
            for member in members:
                if check.read(member) != (root/member).read_bytes():
                    raise SystemExit('ZIP content mismatch')
                if member in MAC and not (check.getinfo(member).external_attr >> 16) & 0o100:
                    raise SystemExit('Mac executable permission missing')
    files = sorted(f for f in root.rglob('*') if f.is_file())
    with (root/'SHA256SUMS').open('x', encoding='utf-8') as out:
        for f in files:
            out.write(f'{pair.digest(f)}  {f.relative_to(root)}\n')


def publish(root, label):
    target = BUILDS / label
    latest = BUILDS / 'Latest'
    if os.path.lexists(target) or (os.path.lexists(latest) and not latest.is_symlink()):
        raise SystemExit('Refusing to overwrite an existing build or unrelated Latest')
    archive(root, label)
    root.rename(target)
    link = root.parent / 'Latest'
    link.symlink_to(label, target_is_directory=True)
    link.replace(latest)
    print('Verified binaries, launcher and ZIPs:', target)


def collect():
    pair.guard()
    name,exe=pair.existing()
    label='NativeKM-W6-'+exe[:10]
    BUILDS.mkdir(mode=0o700,exist_ok=True)
    if BUILDS.is_symlink() or os.path.lexists(BUILDS/label):
        raise SystemExit('Refusing to overwrite an existing version or use a linked Builds folder')
    with tempfile.TemporaryDirectory(dir=BUILDS,prefix='.package-') as folder:
        root=Path(folder)/label
        root.mkdir()
        assemble(root,name,exe)
        publish(root,label)


def assemble(root,name,exe):
    mac=root/'Mac'
    win=root/'Windows'
    mac.mkdir()
    win.mkdir()
    target=win/'NativeKM.exe'
    pair.run(pair.SCP+[pair.HOST+':'+name+'/NativeKM.exe',target])
    if pair.digest(target).upper()!=exe:
        raise SystemExit('Unexpected Windows build')
    local=mac/'NativeKM'
    shutil.copy2(pair.PEER,local)
    if pair.digest(local)!=pair.digest(pair.PEER):
        raise SystemExit('Unexpected Mac build')
    launch=mac/'NativeKM.command'
    launch.write_text('#!/bin/zsh -f\nexec "${0:A:h}/NativeKM" --resident\n')
    launch.chmod(0o700)
    pair.run(['/bin/zsh','-n',launch])
    pair.run([local,'--offline'],stdout=pair.sp.DEVNULL)

if __name__=='__main__':
    os.umask(0o077)
    with (pair.BASE.parents[2]/'KMLink-Reconnect.command').open('r+') as lock:
        fcntl.lockf(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        collect()
