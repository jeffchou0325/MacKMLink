"""Publish a verified kit as real files. Keep the original kit for rollback."""
import os
import plistlib
import re
import shutil
import zipfile
from pathlib import Path

import pair

APP = 'Mac/NativeKM.app'
EXE = 'Windows/NativeKM.exe'
PACKAGES = {'Mac-App': 'NativeKM-Mac.zip', 'Windows': 'NativeKM-Windows.zip'}
HELPERS = ('Windows/Enable-Login.cmd', 'Windows/Disable-Login.cmd')
ENTRIES = (APP, EXE, *HELPERS, *PACKAGES.values(), 'VERSION.txt', 'SHA256SUMS')


def version(app):
    return source_version(app/'Contents/Info.plist')


def source_version(info):
    value = plistlib.loads(info.read_bytes())['CFBundleShortVersionString']
    if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){1,2}', value):
        raise SystemExit('Invalid release version')
    return value


def files(root):
    for p in root.rglob('*'):
        if p.is_symlink():
            raise SystemExit('Linked release content')
        if p.is_file() and p.name != '.DS_Store':
            yield p


def manifest(root):
    return ''.join(f'{pair.digest(p)}  {p.relative_to(root)}\n'
                   for p in sorted(files(root)) if p != root/'SHA256SUMS')


def stage(kit, dest, windows_version):
    if kit.is_symlink() or (kit/'SHA256SUMS').read_text() != manifest(kit):
        raise SystemExit('Archive checksum mismatch')
    mac_version = version(kit/APP)
    if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){1,2}', windows_version):
        raise SystemExit('Invalid Windows version')
    dest.mkdir()
    shutil.copytree(kit/APP, dest/APP, ignore=shutil.ignore_patterns('.DS_Store'))
    (dest/'Windows').mkdir()
    shutil.copy2(kit/EXE, dest/EXE)
    for helper, action in zip(HELPERS, ('enable', 'disable')):
        script = ('@echo off\nsetlocal DisableDelayedExpansion\n'
                  f'"%~dp0NativeKM.exe" --{action}-login\n'
                  'if errorlevel 1 (\n'
                  '  echo Unable to change login. Check the existing shortcut or policy.\n'
                  '  pause\n  exit /b 1\n)\n'
                  f'echo NativeKM login {action}d.\npause\n')
        (dest/helper).write_bytes(script.replace('\n', '\r\n').encode('ascii'))
        # Repeatable ZIP metadata even when the kit is republished locally.
        os.utime(dest/helper, ((kit/EXE).stat().st_mtime,)*2)
    for suffix, name in PACKAGES.items():
        source, = kit.glob(f'*-{suffix}.zip')
        shutil.copyfile(source, dest/name)
    bundle = dest/PACKAGES['Windows']
    with zipfile.ZipFile(bundle, 'a', zipfile.ZIP_DEFLATED) as out:
        for helper in HELPERS:
            out.write(dest/helper, helper)
    with zipfile.ZipFile(bundle) as check:
        if sorted(check.namelist()) != sorted([EXE, *HELPERS]) or any(
                check.read(name) != (dest/name).read_bytes() for name in check.namelist()):
            raise SystemExit('Windows package mismatch')
    (dest/'VERSION.txt').write_text(f'Mac {mac_version}\nWindows {windows_version}\n')
    (dest/'SHA256SUMS').write_text(manifest(dest))


def check_current(builds):
    for path in (builds, builds/'Archive', builds/'Mac', builds/'Windows'):
        if path.is_symlink() or (path.exists() and not path.is_dir()):
            raise SystemExit('Unexpected release folder')
    if not any(os.path.lexists(builds/name) for name in ENTRIES):
        return
    if any((builds/name).is_symlink() or not (builds/name).exists() for name in ENTRIES):
        raise SystemExit('Incomplete or linked current build')
    paths = [*files(builds/APP), *(builds/name for name in ENTRIES[1:-1])]
    expected = ''.join(f'{pair.digest(p)}  {p.relative_to(builds)}\n' for p in sorted(paths))
    if (builds/'SHA256SUMS').read_text() != expected:
        raise SystemExit('Current files changed')


def install(builds, staged, kit, deploy):
    """Use same-volume renames. Restore all moved paths on a failed deployment."""
    check_current(builds)
    target = builds/'Archive'/version(staged/APP)
    if os.path.lexists(target):
        raise SystemExit('Version already archived')
    target.parent.mkdir(exist_ok=True)
    previous = staged.parent/'previous'
    previous.mkdir()
    moves = []

    def move(src, dst):
        if os.path.lexists(dst):
            raise SystemExit('Release destination occupied')
        src.rename(dst)
        moves.append((src, dst))

    try:
        move(kit, target)
        for name in ENTRIES:
            path = builds/name
            path.parent.mkdir(exist_ok=True)
            if path.exists():
                backup = previous/name
                backup.parent.mkdir(exist_ok=True)
                move(path, backup)
            move(staged/name, path)
        check_current(builds)
        deploy()
    except BaseException:
        for src, dst in reversed(moves):
            dst.rename(src)
        raise
    return target
