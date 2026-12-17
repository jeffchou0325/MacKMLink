"""Offline tests. No real gh, Codex, queue, credentials or worker processes."""
import contextlib
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch, Mock
import watch

THREAD = "10000000-0000-4000-8000-000000000001"
OWNER = {"login": watch.OWNER}
OTHER = {"login": "untrusted"}


def comment(key, text, author=OWNER):
    return dict(id=str(key), body=text, author=author)


def issue(n, role="mac", comments=(), author=OWNER):
    return dict(number=n, author=author, title="PRIVATE-TITLE",
                labels=dict(nodes=[dict(name="codex:" + role)], pageInfo=dict(hasNextPage=False)),
                comments=dict(nodes=list(comments)))


def page(*nodes, after=None):
    return dict(nameWithOwner=watch.REPO, visibility="PRIVATE",
                rules=dict(author=OWNER, state="OPEN", createdAt=watch.RULE_DATE, lastEditedAt=None),
                issues=dict(nodes=list(nodes), pageInfo=dict(hasNextPage=bool(after), endCursor=after)))


class WatchTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name) / "state.json"
        self.source = Mock(return_value=page())
        self.send = Mock(return_value="queued")
        guard = patch("watch.subprocess.run", side_effect=AssertionError("no live commands"))
        self.process = guard.start()
        self.addCleanup(guard.stop)

    def tick(self):
        return watch.tick(self.path, "mac", THREAD, self.source, self.send)

    def test_initial_and_restart(self):
        self.source.return_value = page(issue(2), issue(3, "windows", [comment(2, "[Windows] old")]))
        self.assertEqual(self.tick(), "baseline")
        self.assertIsNone(self.tick())
        self.send.assert_not_called()

    def test_batch_once(self):
        self.tick()
        self.source.return_value = page(issue(5), issue(4), issue(3, "windows", [
            comment(7, "[Windows] PRIVATE-DATA"), comment(8, "[Windows] more")]))
        self.assertEqual(self.tick(), "queued 3,4,5")
        self.assertIsNone(self.tick())
        self.send.assert_called_once_with("mac", THREAD, [3,4,5])
        self.assertNotIn("PRIVATE", self.path.read_text())

    def test_routing(self):
        self.tick()
        self.source.return_value = page(issue(1, "other", [comment(9, "[Mac] own")]),
            issue(2, "windows", [comment(3, "[Windows] fake", OTHER), comment(4, "noise")]),
            issue(3, author=OTHER), issue(6,"misc"))
        self.assertIsNone(self.tick())
        self.source.return_value = page(issue(1,"other",[comment(5,"[Windows] ready")]))
        self.assertEqual(self.tick(),"queued 1")
        self.assertEqual(watch.snapshot("windows", lambda _:page(issue(4,"windows"),issue(7,"mac"))), {"task:4":4})

    def test_relabel_duplicate_and_deleted(self):
        self.source.return_value = page(issue(2,"windows"))
        self.tick()
        self.source.return_value = page(issue(2))
        self.assertEqual(self.tick(), "queued 2")
        self.source.return_value = page()
        self.tick()
        self.source.return_value = page(issue(2))
        self.assertIsNone(self.tick())

    def test_rules(self):
        for field, value in [("lastEditedAt","edited"), ("author",OTHER), ("state","CLOSED"), ("createdAt","wrong")]:
            data = page(issue(5))
            data["rules"][field] = value
            self.source.return_value = data
            with self.assertRaises(watch.Stop): self.tick()
        for field in ["visibility","nameWithOwner"]:
            data = page()
            data[field] = "wrong"
            with self.assertRaises(watch.Stop): watch.snapshot("mac",lambda _:data)
        self.assertFalse(self.path.exists())
        self.send.assert_not_called()

    def test_pagination_and_partial_failure(self):
        self.tick()
        before = self.path.read_bytes()
        self.source.side_effect = [page(issue(4),after="a"), watch.Retry()]
        with self.assertRaises(watch.Retry): self.tick()
        self.assertEqual(self.path.read_bytes(),before)
        self.source.side_effect = [page(issue(4),after="a"),page(issue(8))]
        self.assertEqual(self.tick(),"queued 4,8")

    def test_warning_delivered_only_once(self):
        self.tick()
        self.source.return_value = page(issue(6))
        self.send.return_value = "queued_with_warning"
        self.assertEqual(self.tick(),"queued_with_warning 6")
        self.assertIsNone(self.tick())
        self.send.assert_called_once()

    def test_crash_after_submit(self):
        self.tick()
        self.source.return_value = page(issue(5))
        self.send.side_effect = watch.Stop("ambiguous delivery")
        with self.assertRaises(watch.Stop): self.tick()
        with self.assertRaises(watch.Stop): self.tick()
        self.send.assert_called_once()
        self.assertTrue(json.loads(self.path.read_text())["pending"])

    def test_identity_lock(self):
        self.tick()
        with self.assertRaises(watch.Stop):
            watch.tick(self.path, "mac", "another", self.source, self.send)
        with watch.single_instance(self.path.parent):
            with self.assertRaises(watch.Stop):
                with watch.single_instance(self.path.parent): self.fail()

    def test_cli_contract(self):
        self.process.side_effect = None
        self.process.return_value = subprocess.CompletedProcess([],0,b"queued",b"warning: active writer")
        self.assertEqual(watch.enqueue("mac", THREAD, [2,8]), "queued_with_warning")
        argv = self.process.call_args.args[0]
        self.assertEqual(argv[:5],["codex","queue","--thread",THREAD,"--message"])
        self.assertEqual(argv[-1],"--resume")
        self.assertIn("#2 #8",argv[5])
        self.assertNotIn("--last",argv)
        self.assertNotIn("shell",self.process.call_args.kwargs)
        self.process.return_value = subprocess.CompletedProcess([],1,b"",b"")
        with self.assertRaises(watch.Stop): watch.enqueue("mac", THREAD,[3])
        self.process.side_effect = subprocess.TimeoutExpired("codex",30)
        with self.assertRaises(watch.Stop): watch.enqueue("mac", THREAD,[3])

    def test_graphql(self):
        self.process.side_effect = None
        self.process.return_value = subprocess.CompletedProcess([],0,json.dumps({"data":{"repository":page(issue(4))}}).encode())
        self.assertEqual(watch.snapshot("mac"),{"task:4":4})
        self.assertEqual(self.process.call_args.args[0][:5],["gh","api","--hostname","github.com","graphql"])
        self.process.return_value = subprocess.CompletedProcess([],0,b'{"errors":[{}]}')
        with self.assertRaises(watch.Stop): watch.fetch(None)

    def test_clock(self):
        poll = Mock(side_effect=[None,None,watch.Retry(),watch.Retry(),None,watch.Stop()])
        sleep = Mock()
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(watch.Stop):
            watch.watch(poll,clock=lambda:0,sleep=sleep)
        self.assertEqual([c.args[0] for c in sleep.call_args_list],[10,10,20,40,10])

    def test_check_access_absolute_paths(self):
        gh = self.path.parent / "GitHub CLI" / "gh.exe"
        gh.parent.mkdir()
        gh.touch()
        cli = self.path.parent / "codex.exe"
        cli.touch()
        self.process.side_effect = [
            subprocess.CompletedProcess([],0,b"jeffchou0325",b""),
            subprocess.CompletedProcess([],0,b"--thread --resume --message",b""),
            subprocess.CompletedProcess([],0,json.dumps({"data":{"repository":page(issue(4,"windows"))}}).encode(),b"")
        ]
        args = ["watch.py","--role","windows","--check-access","--gh",str(gh),"--codex",str(cli)]
        with patch("sys.argv",args),patch("watch.watch") as loop,patch("watch.save") as save,contextlib.redirect_stdout(io.StringIO()):
            watch.main()
            loop.assert_not_called()
            save.assert_not_called()
        commands = [c.args[0] for c in self.process.call_args_list]
        self.assertEqual([a[0] for a in commands],[str(gh),str(cli),str(gh)])
        self.assertEqual(commands[1][1:],["queue","--help"])
        self.assertNotIn("--message",commands[1])

    def test_wrong_account(self):
        self.process.side_effect = None
        self.process.return_value = subprocess.CompletedProcess([],0,b"other",b"")
        with self.assertRaises(watch.Stop): watch.preflight("gh","codex")
        self.assertEqual(self.process.call_count,1)

    def test_missing_queue_flags(self):
        self.process.side_effect = [subprocess.CompletedProcess([],0,b"jeffchou0325",b""),
                                    subprocess.CompletedProcess([],0,b"--thread",b"")]
        with self.assertRaises(watch.Stop): watch.preflight("gh","codex")

    def test_reject_relative_tool(self):
        with self.assertRaises(watch.Stop): watch.executable("gh","relative/gh.exe")

    def test_explicit_queue_path(self):
        self.process.side_effect = None
        self.process.return_value = subprocess.CompletedProcess([],0,b"queued",b"")
        self.assertEqual(watch.enqueue("windows",THREAD,[3],"C:/Tools/codex.exe"),"queued")
        args = self.process.call_args.args[0]
        self.assertEqual(args[0],"C:/Tools/codex.exe")
        self.assertIn("[Windows]",args[5])

    def test_off_by_default(self):
        with patch("sys.argv",["watch.py"]),contextlib.redirect_stdout(io.StringIO()):
            watch.main()
        self.process.assert_not_called()
