import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import deploy_windows as deploy


class Deployment(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.builds = Path(folder.name).resolve()
        self.exe = 'B' * 64
        self.link = 'C' * 64
        self.name = 'NativeKM-W1/run-0123456789ab'

    def update(self):
        deploy.update(self.builds, self.name, self.exe)

    @patch('pair.powershell')
    def test_current_untouched(self, remote):
        remote.return_value = self.exe + '\n' + self.link
        self.update()
        remote.assert_called_once_with(deploy.CHECK)

    @patch('pair.powershell')
    def test_unknown_install_or_invalid_link_hash(self, remote):
        for link in ('invalid', self.link):
            remote.return_value = 'A' * 64 + '\n' + link
            with self.assertRaises(SystemExit):
                self.update()
            remote.assert_called_once_with(deploy.CHECK)
            remote.reset_mock()

    @patch('time.sleep')
    @patch('pair.powershell')
    def test_retry_after_exit(self, remote, sleep):
        import hashlib
        old = hashlib.sha256(b'old').hexdigest().upper()
        path = self.builds / 'Archive/6.0' / old[:10] / 'Windows/NativeKM.exe'
        path.parent.mkdir(parents=True)
        path.write_bytes(b'old')
        remote.side_effect = [old + '\n' + self.link, 'busy', 'updated']
        self.update()
        sleep.assert_called_once()
        self.assertEqual(remote.call_count, 3)
        self.assertEqual(remote.call_args_list[1], remote.call_args_list[2])


if __name__ == '__main__':
    unittest.main()
