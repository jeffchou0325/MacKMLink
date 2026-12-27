"""Publish verified builds and update darkroom-win without enabling login."""
import os
import sys
import plistlib
import shutil
import fcntl
import tempfile
import zipfile
from pathlib import Path
import pair
import deploy_windows
import mac_signing as signing

BUILDS = pair.BASE.parents[2] / 'Builds'
MAC = ('Mac/NativeKM', 'Mac/NativeKM.command')
WINDOWS = ('Windows/NativeKM.exe',)


def build_app(root, label):
    """Use the verified core from this pair, never a previously installed app."""
    der = signing.identity()
    source = pair.BASE / 'MacApp'
    work = root.parent
    mac = root / 'Mac'
    app = mac / 'NativeKM.app'
    contents = app / 'Contents'
    for subdir in ('MacOS', 'Resources'):
        (contents/subdir).mkdir(parents=True)
    info = plistlib.loads((source/'Info.plist').read_bytes())
    info['NativeKMBuild'] = label.removeprefix('NativeKM-W7-')
    (contents/'Info.plist').write_bytes(plistlib.dumps(info))
    # Keep the process identity that LaunchServices registered with Control Center.
    core = contents/'MacOS/NativeKM'
    shutil.copy2(mac/'NativeKM', core)
    if pair.digest(core) != pair.digest(mac/'NativeKM'):
        raise SystemExit('App core mismatch before signing')
    cache = pair.BASE/'.build/swift-cache'
    pair.run(['swiftc', '-module-cache-path', cache, source/'icon.swift', '-o', work/'drawIcon'])
    (work/'NativeKM.iconset').mkdir()
    pair.run([work/'drawIcon'], cwd=work)
    pair.run(['iconutil', '-c', 'icns', work/'NativeKM.iconset', '-o', contents/'Resources/NativeKM.icns'])
    signing.sign(app, der)
    pair.run([core, '--offline'], stdout=pair.sp.DEVNULL)
    pair.run(['swiftc', '-module-cache-path', cache, source/'Dock.swift', '-o', work/'dock'])
    return app


def archive(root, label):
    """Create portable kits or validate an existing archive from an earlier build."""
    app = build_app(root, label)
    app_files = sorted(f.relative_to(root).as_posix() for f in app.rglob('*') if f.is_file())
    for suffix, members in [('Mac', MAC), ('Windows', WINDOWS), ('Both', MAC + WINDOWS),
                            ('Mac-App', app_files)]:
        paths = {m.removeprefix('Mac/') if suffix == 'Mac-App' else m: root/m for m in members}
        path = root / f'{label}-{suffix}.zip'
        if not path.exists():
            with zipfile.ZipFile(path, 'x', zipfile.ZIP_DEFLATED) as out:
                for member, file in paths.items():
                    out.write(file, member)
        with zipfile.ZipFile(path) as check:
            if sorted(check.namelist()) != sorted(paths):
                raise SystemExit('Unexpected ZIP members')
            for member, file in paths.items():
                if check.read(member) != file.read_bytes():
                    raise SystemExit('ZIP content mismatch')
                if os.access(file, os.X_OK) and not (check.getinfo(member).external_attr >> 16) & 0o100:
                    raise SystemExit('Mac executable permission missing')
    files = sorted(f for f in root.rglob('*') if f.is_file())
    with (root/'SHA256SUMS').open('x', encoding='utf-8') as out:
        for f in files:
            out.write(f'{pair.digest(f)}  {f.relative_to(root)}\n')


def publish(root, label, name, exe):
    target = BUILDS / label
    latest = BUILDS / 'Latest'
    if os.path.lexists(target) or (os.path.lexists(latest) and not latest.is_symlink()):
        raise SystemExit('Refusing to overwrite an existing build or unrelated Latest')
    archive(root, label)
    app = root/'Mac/NativeKM.app'
    der = signing.identity()
    signing.verify(app, der)
    if latest.is_symlink():
        prior = latest/'Mac/NativeKM.app'
        signing.require(prior.resolve().parents[2] == BUILDS, 'unexpected Latest target')
        signing.output(signing.SIGN, '--verify', '--deep', '--strict', prior)
        # The first ad-hoc -> certificate migration needs fresh user consent.
        if signing.designated(prior).startswith('cdhash '):
            signing.require(pair.digest(prior/'Contents/MacOS/NativeKM') ==
                            '84c15933b5b3329fbec5d324c4b5276c0c1341cb50277a29ffa123b399a0cbf2',
                            'unknown ad-hoc predecessor')
            print('First certificate migration: Input Monitoring may need authorization.')
        else:
            signing.verify(prior, der)
            signing.cross_check(prior, app)
    if name is not None:
        deploy_windows.update(BUILDS, name, exe)
    root.rename(target)
    link = root.parent / 'Latest'
    link.symlink_to(label, target_is_directory=True)
    link.replace(latest)
    print('Verified binaries, app and ZIPs:', target)
    # Refresh only an existing NativeKM pin. Dock bookmarks can follow the old inode.
    pair.run([root.parent/'dock', 'refresh', BUILDS])


def prepare_input_check():
    """Build two non-published app revisions; do not launch a permission check."""
    der = signing.identity()
    base = pair.BASE/'.build'
    work = Path(tempfile.mkdtemp(prefix='input-validation-', dir=base))
    apps = []
    try:
        for revision in ('A', 'B'):
            root = work/revision/'kit'
            (root/'Mac').mkdir(parents=True)
            shutil.copy2(pair.PEER, root/'Mac/NativeKM')
            app = build_app(root, 'NativeKM-W7-input-'+revision)
            signing.verify(app, der)
            apps.append(app)
        signing.require(pair.digest(apps[0]/'Contents/MacOS/NativeKM') !=
                        pair.digest(apps[1]/'Contents/MacOS/NativeKM'), 'identical test revisions')
        signing.cross_check(*apps)
    except BaseException:
        shutil.rmtree(work)
        raise
    print('Two signed revisions verified; no permission check launched:', work)


def check_input(work, revision):
    """Run a signed preflight via LaunchServices. Never request privacy access."""
    der = signing.identity()
    base = (pair.BASE/'.build').resolve()
    signing.require(revision in ('A', 'B') and work.resolve().parent == base
                    and work.name.startswith('input-validation-') and not work.is_symlink(),
                    'expected isolated validation directory and revision A or B')
    app = work.resolve()/revision/'kit/Mac/NativeKM.app'
    signing.require(app.resolve() == app, 'linked test app')
    signing.verify(app, der)
    info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
    signing.require(info.get('NativeKMBuild') == 'input-'+revision, 'wrong validation revision')
    with tempfile.TemporaryDirectory(dir=base, prefix='preflight-') as folder:
        receipt = Path(folder)/'status'
        receipt.touch(mode=0o600)
        pair.run(['/usr/bin/open', '-n', '-g', '-W', '--stdout', receipt, app,
                  '--args', '--input-check'])
        result = receipt.read_text().strip()
        signing.require(result in {'NativeKM input-monitoring='+s for s in ('granted','denied','unknown')},
                        'no unambiguous preflight result')
        print('Revision', revision, result)
        if not result.endswith('=granted'):
            raise SystemExit(3)


def collect():
    if sys.argv[1:2] == ['--check-input'] and len(sys.argv) == 4:
        check_input(Path(sys.argv[2]), sys.argv[3])
        return
    if sys.argv[1:] == ['--check-signing']:
        print('Verified user code signing identity:', signing.fingerprint(signing.identity()))
        return
    if sys.argv[1:] == ['--prepare-input-check']:
        prepare_input_check()
        return
    if sys.argv[1:] not in ([], ['--mac-only']):
        raise SystemExit('usage: package_resident.py [--mac-only|--check-signing|--prepare-input-check|--check-input FOLDER A_OR_B]')
    signing.identity()  # Fail before fetching files or changing either installation.
    if sys.argv[1:] == ['--mac-only']:
        # Require the unmodified Windows sources and the matching local kit.
        _, exe, *hashes = (pair.BASE/'.build/pair').read_text().split()
        prior = BUILDS/'Latest'/'Windows/NativeKM.exe'
        if (not pair.re.fullmatch('[A-F0-9]{64}', exe)
                or hashes[:len(pair.FILES)] != [pair.digest(pair.BASE/f) for f in pair.FILES]
                or prior.resolve().parents[2] != BUILDS
                or pair.digest(prior).upper() != exe):
            raise SystemExit('The Windows baseline has changed')
        name = None
        label = 'NativeKM-W7-'+exe[:10]+'-'+pair.digest(pair.PEER)[:10].upper()
    else:
        pair.guard()
        name,exe=pair.existing()
        label='NativeKM-W7-'+exe[:10]
    BUILDS.mkdir(mode=0o700,exist_ok=True)
    if BUILDS.is_symlink() or os.path.lexists(BUILDS/label):
        raise SystemExit('Refusing to overwrite an existing version or use a linked Builds folder')
    with tempfile.TemporaryDirectory(dir=BUILDS,prefix='.package-') as folder:
        root=Path(folder)/label
        root.mkdir()
        assemble(root,name,exe)
        publish(root,label,name,exe)


def assemble(root,name,exe):
    mac=root/'Mac'
    win=root/'Windows'
    mac.mkdir()
    win.mkdir()
    target=win/'NativeKM.exe'
    if name is None:
        shutil.copy2(BUILDS/'Latest'/'Windows/NativeKM.exe', target)
    else:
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
