"""Offline checks for the interactive handoff. No scheduler or SSH calls."""
import base64
import unittest
import desktop_session
import pair


class SessionTest(unittest.TestCase):
    def setUp(self):
        prefix = """$t='NativeKM-Desktop-0123456789abcdef';$b="$pwd\\DeskCheck.exe";$arg='test 12345678'
"""
        self.registration, self.launch = desktop_session.scripts(prefix, 'A'*64, '12345678')

    def test_relogin(self):
        for session in ('1/123', '2/14420', '37/9876'):
            command = self.launch(session)
            self.assertIn("$before='"+session+"'", command)
            self.assertIn('RunEx($null,4,$session,', command)
            self.assertNotIn('Start-ScheduledTask', command)
            self.assertEqual(command.count('RunEx('), 1)
            self.assertLess(command.index('session changed'), command.index('RunEx('))
            self.assertIn('session changed after action', command)
            self.assertIn('GetOwnerSid', command)
            self.assertIn('physicalConsoleReady=1', command)
            self.assertIn('RunLevel -ne 0', command)
        self.assertIn('-LogonType Interactive -RunLevel Limited', self.registration)

    def test_invalid_identity(self):
        for identity in ('', '0/123', '2/0', '1', '2/1;exit', '2/3\n1/3'):
            with self.assertRaises(ValueError):
                self.launch(identity)

    def test_transport_budget(self):
        for script in (self.registration, self.launch('12345/123456789')):
            source = 'X'*125 + pair.checked('NativeKM-W1/run-'+'a'*12, 'B'*64) + script
            self.assertLessEqual(len(base64.b64encode(source.encode('utf-16le'))), 8000)
