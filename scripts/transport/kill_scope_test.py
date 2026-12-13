"""Real run of `termctl daemon stop --all` scoped to where it is run
(quit-scope EC-22): through a link narrowed to a principal (`term client
connect` to another machine) it ends only the sessions that principal
started there, never the other machine's core or its other sessions:

    python3 -I scripts/transport/kill_scope_test.py [path/to/term]
"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # -I does not add it
from harness import Core, check, verdict  # noqa: E402


def alive(core, sid):
    rows = core.ctl("ls").stdout.split("\n")[1:]
    return any(r.split() and r.split()[0] == str(sid) and r.split()[1] != "exit" for r in rows)


def main(term):
    remote = Core(term, "tks-")
    env = dict(remote.env, PATH=HERE + os.pathsep + os.environ["PATH"], TERM_ADAPTER_TERM=term)
    env.pop("TERM_SESSION_DIR")
    connect = lambda *cmd: subprocess.run([term, "client", "connect", "stdio:" + remote.work + "/s", "--", *cmd], env=env, capture_output=True, text=True, timeout=30)  # noqa: E731
    try:
        theirs = remote.session("sleep", "300")
        r = connect(remote.ctl_bin, "new", "--", "sleep", "300")
        ours = int(r.stdout.strip() or 0)
        check("a session started through the link", r.returncode == 0 and ours > 0, (r.returncode, r.stdout, r.stderr))
        r = connect(remote.ctl_bin, "daemon", "stop", "--all")
        check("stop --all through the link says what it could end", r.returncode == 0 and "ended 1 of 2" in r.stdout, (r.returncode, r.stdout, r.stderr))
        check("the session it started is gone", not alive(remote, ours), remote.ctl("ls").stdout)
        check("the other machine's own session still runs", alive(remote, theirs), remote.ctl("ls").stdout)
    finally:
        remote.close()
    verdict()


if __name__ == "__main__":
    main(os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "bin/term"))
