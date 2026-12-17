"""Real-time offline integration check with a private PATH containing only stubs."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from test_watch import page, issue, comment, THREAD


def stub(name, source):
    path = Path(name)
    path.write_text("#!" + sys.executable + "\n" + source)
    path.chmod(0o700)


def run():
    with tempfile.TemporaryDirectory() as d:
        root = Path(d)
        folder = root / "Tools" / "IssueWatcher"
        folder.mkdir(parents=True)
        worker = Path(shutil.copy(Path(__file__).with_name("watch.py"), folder))
        (root / "baseline").write_text(json.dumps({"data":{"repository":page(issue(2,"windows"))}}))
        (root / "changed").write_text(json.dumps({"data":{"repository":page(
            issue(2,"windows",[comment(9,"[Windows] PRIVATE_FIXTURE")]),issue(4))}}))
        stub(root / "gh", """import time, pathlib, sys
if sys.argv[1:5] == ["api","--hostname","github.com","user"]:
    print("jeffchou0325")
    sys.exit(0)
assert sys.argv[1:5] == ["api","--hostname","github.com","graphql"]
stamp = pathlib.Path("polls")
fixture = "changed" if stamp.exists() else "baseline"
with stamp.open("a") as out: print(time.monotonic(),file=out)
print(pathlib.Path(fixture).read_text())
""")
        stub(root / "codex", """import sys,json,time
if sys.argv[1:] == ["queue","--help"]:
    print("--thread --message --resume")
    sys.exit(0)
with open("calls","a") as out: print(json.dumps([time.monotonic(),sys.argv[1:]]),file=out)
print("warning: simulated writer conflict",file=sys.stderr)
""")
        env = {"PATH":d, "HOME":d, "PYTHONDONTWRITEBYTECODE":"1"}
        cmd = [sys.executable, "-B", str(worker), "--enable", "--role","mac","--thread",THREAD]
        for phase in [1,2]:
            proc = subprocess.Popen(cmd, env=env, cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            try:
                deadline = time.monotonic()+35
                while time.monotonic()<deadline:
                    assert proc.poll() is None, proc.stdout.read()
                    if (root/"polls").exists() and len((root/"polls").read_text().splitlines()) >= phase+2:
                        time.sleep(.5)
                        break
                    time.sleep(.1)
                else:
                    raise AssertionError("poll timeout")
            finally:
                proc.terminate()
                output = proc.communicate(timeout=5)[0]
            assert b"PRIVATE_FIXTURE" not in output
        stamps = list(map(float,(root/"polls").read_text().splitlines()))
        intervals = [round(stamps[i+1]-stamps[i],2) for i in [0,1]]
        assert all(9.5 <= n <= 10.5 for n in intervals), intervals
        calls = (root/"calls").read_text().splitlines()
        assert len(calls)==1
        when,args = json.loads(calls[0])
        assert stamps[1] <= when < stamps[2]
        assert args[:4] == ["queue","--thread",THREAD,"--message"] and args[-1]=="--resume"
        assert "#2 #4" in args[4] and "PRIVATE_FIXTURE" not in args[4]
        state = (root/"logs/issue-watcher/state.json").read_text()
        assert "PRIVATE_FIXTURE" not in state and json.loads(state)["last"]=="queued_with_warning"
        print("PASS offline stubs: intervals",intervals,"polls",len(stamps),"queued",len(calls),"restart dedup OK")


if __name__ == "__main__":
    run()
