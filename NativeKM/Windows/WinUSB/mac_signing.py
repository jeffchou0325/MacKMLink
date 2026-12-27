"""NativeKM user-only signing. No key creation, trust writes or ad-hoc fallback."""
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shlex
import stat
import subprocess
import tempfile

BUNDLE = 'local.nativekm.w6'
NAME = 'NativeKM Local Code Signing'
PIN = Path.home() / 'Library/Application Support/NativeKM/Signing/certificate.der'
SEC = '/usr/bin/security'
SIGN = '/usr/bin/codesign'


def require(ok, reason):
    if not ok:
        raise SystemExit('NativeKM signing: ' + reason)


def output(*args):
    result = subprocess.run(args, capture_output=True, timeout=60)
    require(result.returncode == 0, f'{Path(args[0]).name} {args[1]} failed ({result.returncode})')
    return result.stdout


def fingerprint(der):
    # security and codesign select an identity by its SHA-1 certificate locator.
    # The actual signed leaf must also match the entire pinned DER.
    return hashlib.sha1(der).hexdigest().upper()


def read_pin():
    require(os.getuid() == os.geteuid() != 0, 'run as the signed-in user')
    try:
        for path in (PIN.parent.parent, PIN.parent, PIN):
            st = path.lstat()
            require(st.st_uid == os.getuid() and not st.st_mode & 0o022 and
                    (stat.S_ISDIR(st.st_mode) if path != PIN else
                     stat.S_ISREG(st.st_mode) and st.st_nlink == 1 and 0 < st.st_size <= 16384),
                    'unsafe certificate pin')
        require(PIN.resolve(strict=True) == PIN, 'linked certificate path')
        return PIN.read_bytes()
    except OSError:
        raise SystemExit('NativeKM signing: missing or unreadable user certificate.der') from None


def check_policy(entry):
    settings = entry.get('trustSettings', []) if isinstance(entry, dict) else []
    require(isinstance(settings, list) and len(settings) == 1 and isinstance(settings[0], dict),
            'expected exactly one user trust rule')
    rule = settings[0]
    require(rule.get('kSecTrustSettingsPolicyName') == 'CodeSigning' and
            rule.get('kSecTrustSettingsPolicy') == bytes.fromhex('2a864886f763640110') and
            rule.get('kSecTrustSettingsResult', 1) == 1 and
            'kSecTrustSettingsAllowedError' not in rule, 'expected code signing trust only')


def identity():
    der = read_pin()
    fp = fingerprint(der)
    login = shlex.split(output(SEC, 'login-keychain').decode())
    require(len(login) == 1 and login[0] in shlex.split(output(SEC, 'list-keychains', '-d', 'user').decode()),
            'login keychain is not in user search list')
    ids = output(SEC, 'find-identity', '-v', '-p', 'codesigning', login[0]).decode()
    require(len(re.findall(r'(?m)^\s*\d+\) '+fp+' "'+re.escape(NAME)+r'"\s*$', ids)) == 1,
            'pinned identity missing, expired or untrusted')
    with tempfile.TemporaryDirectory(prefix='NativeKM-policy-') as folder:
        for flags in ([], ['-d']):
            path = Path(folder) / 'policy.plist'
            result = subprocess.run([SEC, 'trust-settings-export', *flags, path],
                                    capture_output=True, timeout=15)
            if flags and result.returncode and b'No Trust Settings' in result.stderr+result.stdout:
                continue
            require(result.returncode == 0, 'cannot verify trust scope')
            records = plistlib.loads(path.read_bytes())['trustList']
            path.unlink()
            if flags:
                require(fp not in records, 'identity trusted outside the user domain')
            else:
                check_policy(records.get(fp))
    output(SEC, 'verify-cert', '-L', '-p', 'codeSign', '-c', PIN)
    basic = subprocess.run([SEC, 'verify-cert', '-L', '-p', 'basic', '-c', PIN],
                           capture_output=True, timeout=15)
    require(basic.returncode and b'CSSMERR_TP_NOT_TRUSTED' in basic.stdout+basic.stderr,
            'general trust must be absent')
    require(read_pin() == der, 'certificate pin changed')
    return der


def designated(app):
    result = subprocess.run([SIGN, '-d', '-r-', app], capture_output=True, timeout=15)
    rows = [line.split('designated => ', 1)[1] for line in
            (result.stdout+result.stderr).decode().splitlines() if 'designated => ' in line]
    require(result.returncode == 0 and len(rows) == 1, 'missing designated requirement')
    return rows[0]


def verify(app, der):
    output(SIGN, '--verify', '--deep', '--strict', app)
    with tempfile.TemporaryDirectory(prefix='NativeKM-leaf-') as folder:
        prefix = Path(folder) / 'leaf'
        output(SIGN, '-d', '--extract-certificates='+str(prefix), app)
        require((Path(folder)/'leaf0').read_bytes() == der, 'signing certificate mismatch')
    expected = f'identifier "{BUNDLE}" and certificate leaf = H"{fingerprint(der).lower()}"'
    require(designated(app) == expected, 'unexpected designated requirement')


def sign(app, der):
    info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
    require(info.get('CFBundleIdentifier') == BUNDLE and info.get('CFBundleExecutable') == 'NativeKM'
            and app.name == 'NativeKM.app' and not app.is_symlink()
            and not any(p.is_symlink() for p in app.rglob('*')), 'unexpected app identity or contents')
    require(read_pin() == der, 'certificate pin changed before signing')
    output(SIGN, '--force', '--sign', fingerprint(der), '--timestamp=none', app)
    verify(app, der)


def cross_check(first, second):
    for source, target in ((first, second), (second, first)):
        output(SIGN, '--verify', '--strict', '-R='+designated(source), target)
