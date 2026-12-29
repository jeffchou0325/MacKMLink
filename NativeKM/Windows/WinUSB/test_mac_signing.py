"""Offline signing gates. No use of real keychains, trust or privacy prompts."""
import plistlib
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import mac_signing as sign
import package_resident as pkg


class SigningTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.pin = self.root/'support/Signing/certificate.der'
        self.pin.parent.mkdir(parents=True)
        self.pin.write_bytes(b'fixture certificate')
        self.der = self.pin.read_bytes()
        self.fp = sign.fingerprint(self.der)
        self.rule = {'kSecTrustSettingsPolicyName': 'CodeSigning',
                     'kSecTrustSettingsPolicy': bytes.fromhex('2a864886f763640110')}
        self.record = {'trustSettings': [self.rule]}
        self.user = {self.fp: self.record}
        self.admin = {}
        self.pin_patch = patch.object(sign, 'PIN', self.pin)
        self.pin_patch.start()
        self.addCleanup(self.pin_patch.stop)

    def fake(self, cmd, **kwargs):
        self.assertEqual(cmd[0], sign.SEC)
        if cmd[1]=='login-keychain':
            out = b'"/fake/login"'
        elif cmd[1]=='list-keychains':
            out = b'"/fake/login"'
        elif cmd[1]=='find-identity':
            out = f'  1) {self.fp} "{sign.NAME}"\n'.encode()
        elif cmd[1]=='trust-settings-export':
            records = self.admin if '-d' in cmd else self.user
            Path(cmd[-1]).write_bytes(plistlib.dumps({'trustList': records}))
            out = b''
        elif cmd[1]=='verify-cert':
            if 'basic' in cmd:
                return subprocess.CompletedProcess(cmd, 1, b'CSSMERR_TP_NOT_TRUSTED', b'')
            out = b'OK'
        else:
            self.fail('unapproved security command')
        return subprocess.CompletedProcess(cmd, 0, out, b'')

    def test_user_only(self):
        with patch.object(sign.subprocess, 'run', side_effect=self.fake):
            self.assertEqual(sign.identity(), self.der)
            self.admin[self.fp] = self.record
            with self.assertRaisesRegex(SystemExit, 'outside'):
                sign.identity()
            self.admin.clear()
            self.user.clear()
            with self.assertRaisesRegex(SystemExit, 'one user'):
                sign.identity()

    def test_reject_wider_policies(self):
        for rules in ([], [{}], [self.rule, self.rule],
                      [dict(self.rule, kSecTrustSettingsPolicyName='SSL')],
                      [dict(self.rule, kSecTrustSettingsAllowedError=1)],
                      [dict(self.rule, kSecTrustSettingsResult=2)]):
            with self.subTest(rules=rules), self.assertRaises(SystemExit):
                sign.check_policy({'trustSettings': rules})

    def test_unsafe_pin(self):
        self.pin.chmod(0o666)
        with self.assertRaises(SystemExit):
            sign.read_pin()
        self.pin.unlink()
        self.pin.symlink_to(self.root/'other')
        with self.assertRaises(SystemExit):
            sign.read_pin()

    def test_no_fallback_or_publish(self):
        self.pin.unlink()
        for mode in ([], ['--mac-only'], ['--prepare-input-check']):
            with patch.object(pkg.sys, 'argv', ['package_resident.py']+mode), \
                 patch.object(pkg, 'publish') as publish, patch.object(pkg.pair, 'guard') as remote:
                with self.assertRaisesRegex(SystemExit, 'certificate.der'):
                    pkg.collect()
                publish.assert_not_called()
                remote.assert_not_called()

    def test_exact_leaf_and_identity(self):
        app = self.root/'NativeKM.app'
        (app/'Contents').mkdir(parents=True)
        info = app/'Contents/Info.plist'
        info.write_bytes(plistlib.dumps({'CFBundleIdentifier': sign.BUNDLE, 'CFBundleExecutable':'NativeKM'}))
        calls = []
        def output(*args):
            calls.append(args)
            if args[1]=='-d':
                Path(args[2].split('=',1)[1]+'0').write_bytes(self.der)
        expected = f'identifier "{sign.BUNDLE}" and certificate leaf = H"{self.fp.lower()}"'
        with patch.object(sign, 'output', side_effect=output), patch.object(sign, 'designated', return_value=expected) as dr:
            sign.sign(app,self.der)
            self.assertEqual(calls[0],(sign.SIGN,'--force','--sign',self.fp,'--timestamp=none',app))
            dr.return_value='cdhash H"old"'
            with self.assertRaisesRegex(SystemExit,'requirement'):
                sign.verify(app,self.der)
            with self.assertRaisesRegex(SystemExit,'certificate mismatch'):
                sign.verify(app,b'wrong leaf')
            info.write_bytes(plistlib.dumps({'CFBundleIdentifier':'other'}))
            with self.assertRaisesRegex(SystemExit,'app identity'):
                sign.sign(app,self.der)

    def test_cross_check_both_directions(self):
        with patch.object(sign,'designated',side_effect=['A','B']), patch.object(sign,'output') as out:
            sign.cross_check('first','second')
            self.assertEqual([c.args[-2:] for c in out.call_args_list],[('-R=A','second'),('-R=B','first')])

    def test_probe_requires_exact_revision_and_verified_result(self):
        work = self.root/'.build/input-validation-case'
        contents = work/'A/kit/Mac/NativeKM.app/Contents'
        contents.mkdir(parents=True)
        plist = contents/'Info.plist'
        plist.write_bytes(plistlib.dumps({'NativeKMBuild':'input-A'}))
        with patch.object(pkg.pair,'BASE',self.root), patch.object(sign,'identity',return_value=self.der), \
             patch.object(sign,'verify'), patch.object(pkg.pair,'run') as run:
            with self.assertRaises(SystemExit):
                pkg.check_input(work,'../B')
            run.assert_not_called()
            for status in ('denied','unknown','granted',''):
                def launch(cmd):
                    self.assertEqual(cmd[-2:],['--args','--input-check'])
                    self.assertEqual(cmd[-3],contents.parent)
                    Path(cmd[cmd.index('--stdout')+1]).write_text('NativeKM input-monitoring='+status)
                run.side_effect=launch
                if status=='granted':
                    pkg.check_input(work,'A')
                else:
                    with self.assertRaises(SystemExit):
                        pkg.check_input(work,'A')
            self.assertEqual(list(work.parent.iterdir()),[work])

    def test_refuse_changed_signer_before_windows_or_current(self):
        old = self.root/'Mac/NativeKM.app'
        old.mkdir(parents=True)
        (old/'original').write_bytes(b'original')
        with patch.object(pkg,'BUILDS',self.root), patch.object(pkg,'archive'), \
             patch.object(pkg.layout,'check_current'), \
             patch.object(sign,'identity',return_value=self.der), patch.object(sign,'output'), \
             patch.object(sign,'designated',return_value='another signer'), \
             patch.object(sign,'verify',side_effect=[None,SystemExit('mismatch')]), \
             patch.object(pkg.deploy_windows,'update') as update:
            with self.assertRaisesRegex(SystemExit,'mismatch'):
                pkg.publish(self.root/'candidate','new','peer','hash')
            update.assert_not_called()
            self.assertEqual((old/'original').read_bytes(),b'original')


if __name__=='__main__':
    unittest.main()
