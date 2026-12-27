"""Offline supervisor tests. Local fixture subprocess only. No device or network access."""
import signal
import unittest
from unittest.mock import patch

import pair
import desktop_file
import tempfile
from pathlib import Path

LOGIN = 'W2 windows login=confirmed\n'
TIMEOUT = LOGIN + 'FAIL transferTimeout error=258\n'
ACK = LOGIN + 'PASS W2 windows logout=confirmed pulses=10 elapsedMs=4020\n'


class DesktopFileTests(unittest.TestCase):
    @patch.object(pair,'guard')
    @patch.object(pair,'powershell')
    def test_wait_for_both_consents_and_completions(self,ps,guard):
        with tempfile.TemporaryDirectory() as directory:
            peer=Path(directory)/'peer'
            peer.write_text('#!/bin/sh\necho "W5 local consent"\nread answer && test "$answer" = go\n')
            peer.chmod(0o700)
            with patch.object(pair,'PEER',peer):
                for replies,expected in [(['closed'],'Windows preparation stopped'),
                                         (['go','failed'],'Windows completion unconfirmed')]:
                    ps.side_effect=replies
                    with self.assertRaisesRegex(SystemExit,expected):
                        desktop_file.transfer('example','exe','12345678','win')
                ps.side_effect=['go','ok']
                desktop_file.transfer('example','exe','12345678','mac')
                self.assertIn('--file-to-mac 12345678',ps.call_args_list[-2].args[0])
                self.assertIn('W5-12345678.done',ps.call_args_list[-1].args[0])


class SupervisorTests(unittest.TestCase):
    @patch.object(pair.secrets,'randbelow',side_effect=range(4))
    @patch.object(pair,'usb')
    def test_files_reopen_each_direction(self,usb,rng):
        pair.file_sessions('test','exe','file-recover')
        calls=[c.args for c in usb.call_args_list]
        self.assertEqual([c[3] for c in calls],['file-drop','file-test','file-backdrop','file-back'])
        self.assertEqual(len(set(c[2] for c in calls)),4)

    @patch.object(pair,'usb',side_effect=SystemExit('unclean'))
    def test_files_no_retry_after_cleanup_error(self,usb):
        with self.assertRaisesRegex(SystemExit,'unclean'):
            pair.file_sessions('test','exe','file-recover')
        self.assertEqual(usb.call_count,1)

    @patch.object(pair.secrets,'randbelow',return_value=0)
    @patch.object(pair,'usb')
    def test_files_no_session_reuse(self,usb,rng):
        with self.assertRaisesRegex(SystemExit,'Duplicate W5'):
            pair.file_sessions('test','exe','file-recover')
        self.assertEqual(usb.call_count,1)

    def test_success_requires_two_exits_login_and_exact_count(self):
        pair.check_session('session',0,0,ACK)
        for args in [(1,0,ACK),(0,1,ACK),(0,0,ACK.removeprefix(LOGIN)),(0,0,LOGIN),
                     (0,0,ACK.replace('10 ','100 ')),(0,0,ACK.replace('confirmed','rejected'))]:
            with self.assertRaises(SystemExit):
                pair.check_session('session',*args)
        with self.assertRaises(SystemExit):
            pair.check_session('soak',0,0,ACK)

    def test_abort_on_protocol_or_remote_failure(self):
        for args in [(1,21,TIMEOUT),(21,255,TIMEOUT),(21,1,'FAIL changed'),
                     (21,21,TIMEOUT.removeprefix(LOGIN)),(21,21,LOGIN+'FAIL pulseMismatch')]:
            with self.assertRaises(SystemExit):
                pair.check_session('session',*args)

    def test_loss_in_either_direction(self):
        for args in [('session',21,21,TIMEOUT),('drop-mac',-signal.SIGTERM,21,TIMEOUT),
                     ('drop',21,20,LOGIN+'FAIL plannedDisconnect error=0\n')]:
            with self.assertRaises(pair.LostHeartbeat):
                pair.check_session(*args)
        for m in ['drop','drop-mac']:
            with self.assertRaises(SystemExit):
                pair.check_session(m,0,0,ACK)

    @patch.object(pair.time,'sleep')
    @patch.object(pair,'usb')
    def test_retry_budget_and_fresh_identity(self,usb,sleep):
        usb.side_effect=pair.LostHeartbeat
        with self.assertRaisesRegex(SystemExit,'limit'):
            pair.lifecycle('example','example','session')
        self.assertEqual(len({call.args[2] for call in usb.call_args_list}),3)
        self.assertEqual([c.args[0] for c in sleep.call_args_list],[1,2])

    @patch.object(pair.time,'sleep')
    @patch.object(pair,'usb')
    def test_no_retry_on_identity_failure(self,usb,sleep):
        usb.side_effect=SystemExit('identity')
        with self.assertRaisesRegex(SystemExit,'identity'):
            pair.lifecycle('example','example','reconnect')
        self.assertEqual(usb.call_count,1)
        sleep.assert_not_called()

    @patch.object(pair.time,'sleep')
    @patch.object(pair,'usb')
    def test_reconnect_requires_clean_session_after_injection(self,usb,sleep):
        for mode,first in [('reconnect','drop'),('reconnect-mac','drop-mac'),('soak','soak')]:
            usb.reset_mock()
            sleep.reset_mock()
            usb.side_effect=[pair.LostHeartbeat(), None]
            pair.lifecycle('example','example',mode)
            previous,after=usb.call_args_list
            self.assertEqual(previous.args[3],first)
            self.assertEqual(after.args[3],'soak' if mode=='soak' else 'session')
            self.assertNotEqual(previous.args[2],after.args[2])
            sleep.assert_called_once_with(1)

    @patch.object(pair.secrets,'randbelow',return_value=4)
    @patch.object(pair.time,'sleep')
    @patch.object(pair,'usb',side_effect=pair.LostHeartbeat)
    def test_reuse_refused(self,usb,sleep,rng):
        with self.assertRaisesRegex(SystemExit,'Duplicate'):
            pair.lifecycle('example','example','soak')
        self.assertEqual(usb.call_count,1)


if __name__ == '__main__':
    unittest.main()
