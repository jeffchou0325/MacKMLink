"""Exercise real kit, ZIP and filesystem operations without deploying."""
import plistlib
from pathlib import Path
import subprocess
import tempfile
import unittest
import zipfile

import release_layout as layout


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.builds = self.root/'Builds'
        self.builds.mkdir()

    def prepare(self, name, version, windows):
        kit = self.root/name/'kit'
        app = kit/layout.APP
        (app/'Contents').mkdir(parents=True)
        (app/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString':version}))
        (kit/'Windows').mkdir()
        (kit/layout.EXE).write_bytes(windows.encode())
        with zipfile.ZipFile(kit/'fixture-Windows.zip','w') as z:
            z.write(kit/layout.EXE,layout.EXE)
        with zipfile.ZipFile(kit/'fixture-Mac-App.zip','w') as z:
            z.write(app/'Contents/Info.plist','NativeKM.app/Contents/Info.plist')
        (kit/'SHA256SUMS').write_text(layout.manifest(kit))
        staged = kit.parent/'current'
        layout.stage(kit,staged,windows)
        return staged,kit

    def test_two_versions_and_mac_only(self):
        for v,w in [('7.0.11','7.0.10'),('8.0.0','8.0.0'),('8.0.1','8.0.0')]:
            layout.install(self.builds,*self.prepare(v,v,w),lambda:None)
            self.assertEqual((self.builds/layout.EXE).read_text(),w)
            self.assertEqual(layout.version(self.builds/layout.APP),v)
            self.assertEqual((self.builds/'VERSION.txt').read_text(),f'Mac {v}\nWindows {w}\n')
            self.assertFalse(any(path.is_symlink() for path in self.builds.rglob('*')))
            with zipfile.ZipFile(self.builds/'NativeKM-Windows.zip') as z:
                self.assertEqual(z.read(layout.EXE),w.encode())
                for helper in layout.HELPERS:
                    self.assertEqual(z.read(helper),(self.builds/helper).read_bytes())
        self.assertEqual((self.builds/'Archive/7.0.11'/layout.EXE).read_text(),'7.0.10')
        with self.assertRaisesRegex(SystemExit,'already archived'):
            layout.install(self.builds,*self.prepare('duplicate','8.0.1','8.0.1'),self.fail)

    def test_failure_preserves_previous_files(self):
        layout.install(self.builds,*self.prepare('a','7.0.11','7.0.10'),lambda:None)
        before=layout.manifest(self.builds)
        def fail():
            raise OSError('deployment error')
        with self.assertRaisesRegex(OSError,'deployment error'):
            layout.install(self.builds,*self.prepare('b','8.0.0','8.0.0'),fail)
        layout.check_current(self.builds)
        self.assertEqual(layout.manifest(self.builds),before)
        self.assertFalse((self.builds/'Archive/8.0.0').exists())

    def test_changed_and_linked_destination(self):
        layout.install(self.builds,*self.prepare('a','7.0.11','7.0.10'),lambda:None)
        exe=self.builds/layout.EXE
        exe.write_bytes(b'other')
        with self.assertRaisesRegex(SystemExit,'changed'):
            layout.check_current(self.builds)
        exe.unlink()
        exe.symlink_to(self.builds/'Archive/7.0.11'/layout.EXE)
        with self.assertRaisesRegex(SystemExit,'linked'):
            layout.check_current(self.builds)

    def test_windows_default_policy(self):
        binary=self.root/'login-default'
        source=r'''
#include "login_default.hpp"
#include <cassert>
int main(){
    using namespace km::w6;
    const auto local=L"C:\\Local";
    assert(defaultLoginLocation(L"C:\\My Repo\\Builds\\Windows\\NativeKM.exe",local));
    assert(defaultLoginLocation(L"C:\\Local\\NativeKM\\NativeKM.exe",local));
    assert(!defaultLoginLocation(L"C:\\Builds\\Archive\\8.0\\Windows\\NativeKM.exe",local));
    assert(!defaultLoginLocation(L"C:\\temp\\NativeKM.exe",local));
    bool fresh=true,enabled=false;
    int calls=0;
    auto start=[&](bool eligible){
        firstLoginDefault(eligible,[&]{bool value=fresh;fresh=false;return value;},
            [&]{return !enabled;},[&]{enabled=true;calls++;});
    };
    start(false);assert(fresh && calls==0);
    start(true);assert(enabled && calls==1);
    enabled=false;start(true);assert(!enabled && calls==1);
    fresh=true;enabled=true;start(true);assert(calls==1 && !fresh);
}
'''
        subprocess.run(['clang++','-std=c++17','-Wall','-Wextra','-Werror','-I',str(Path(__file__).parent),
                        '-x','c++','-','-o',binary],input=source,text=True,check=True)
        subprocess.run([binary],check=True)
