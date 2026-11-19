"""Real run of `term client connect | attach <scheme>:<target>` with the
smallest helper (term-adapter-local, beside this file):

    python3 -I scripts/transport/remote_test.py [path/to/term]

"Remote" is a session core in a dir of its own; the helper forwards to it.
Checks that every term command in `connect -- …` reaches it (and is in no
session of it), the command's exit code, that nothing is left behind, an
unknown scheme, a helper that cannot connect, a helper that dies while the
command runs, `attach` showing a remote session in a terminal and detaching,
and bad usage.
"""
import glob
import os
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # -I does not add it
from harness import Core, check, verdict, wait_for  # noqa: E402

LEFT = "/tmp/term-%d-r-*" % os.getuid()


def main(term):
    remote, local = Core(term, "trr-"), Core(term, "trl-")
    env = dict(local.env, PATH=HERE + os.pathsep + os.environ["PATH"])
    target = "local:" + remote.work + "/s"
    before = set(glob.glob(LEFT))
    connect = lambda *cmd, **kw: subprocess.run([term, "client", "connect", target, "--", *cmd], env=env, capture_output=True, text=True, timeout=30, **kw)  # noqa: E731
    try:
        sid = remote.session("/bin/sh", "-c", "echo REMOTE_MARK; exec sleep 300")
        r = connect(term, "session", "read", str(sid))
        check("a term command in connect reaches the other machine", r.returncode == 0 and "REMOTE_MARK" in r.stdout, (r.returncode, r.stdout, r.stderr))
        r = connect("/bin/sh", "-c", 'echo "[$TERM_SESSION_ID]"; exit 7')
        check("the command is in no session there, and its exit code is connect's", r.returncode == 7 and r.stdout.strip() == "[]", (r.returncode, r.stdout))
        check("nothing is left behind (helper, dir)", set(glob.glob(LEFT)) <= before and not helpers(), (set(glob.glob(LEFT)) - before, helpers()))
        r = subprocess.run([term, "client", "connect", "nope:x", "--", "true"], env=env, capture_output=True, text=True, timeout=10)
        check("an unknown scheme says which helper is missing", r.returncode == 1 and "term-adapter-nope" in r.stderr, r.stderr)
        r = subprocess.run([term, "client", "connect", "local:/nonexistent", "--", "true"], env=env, capture_output=True, text=True, timeout=30)
        check("a helper that cannot connect fails connect", r.returncode == 1 and "could not connect" in r.stderr, (r.returncode, r.stderr))
        p = subprocess.Popen([term, "client", "connect", target, "--", "sleep", "30"], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        pids = wait_for(helpers, 10)
        start = time.time()
        for pid in pids:
            os.kill(pid, signal.SIGKILL)
        err = p.communicate(timeout=10)[1]
        check("a helper that dies ends the command and connect", p.returncode == 1 and time.time() - start < 5 and "ended" in err, (p.returncode, err))
        check("and nothing is left behind", wait_for(lambda: set(glob.glob(LEFT)) <= before, 3), set(glob.glob(LEFT)) - before)
        p = subprocess.Popen([term, "client", "connect", target, "--", "sleep", "30"], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        stale = wait_for(lambda: [d for d in glob.glob(LEFT) if "-r-%d-" % p.pid in d], 10)
        p.kill()  # what a session kill does to it: no cleanup
        p.wait(5)
        wait_for(lambda: not helpers(), 5)
        check("a connect killed -9 leaves its dir", stale and all(os.path.isdir(d) for d in stale), stale)
        connect("true")
        check("the next connect sweeps it", stale and not any(os.path.exists(d) for d in stale), stale)
        attach(term, local, env, target, sid)
        for bad in (["attach", target], ["attach", target, "x"], ["connect", target, "extra"]):
            r = subprocess.run([term, "client", *bad], env=env, capture_output=True, text=True, timeout=10)
            check("usage: client %s → exit 1" % " ".join(bad[0:1] + bad[2:]), r.returncode == 1 and "usage" in r.stderr, r.stderr)
    finally:
        remote.close()
        local.close()
    verdict()


def attach(term, local, env, target, sid):
    """attach shows the remote session in a terminal (a local session) and detaches."""
    host = local.run("session", "new", "-s", "70x10", "-e", "PATH=" + env["PATH"], "--", term, "client", "attach", target, str(sid), "--tty").stdout.strip()
    check("attach shows a session of the other machine", wait_for(lambda: "REMOTE_MARK" in local.run("session", "read", host).stdout, 10), local.run("session", "read", host).stdout)
    local.run("session", "send", host, "--key", "Enter", "~.")
    check("Enter ~. detaches, and connect ends", wait_for(lambda: "exited" in local.run("session", "ls").stdout.split(host, 1)[-1].split("\n")[0] or not helpers(), 10), local.run("session", "ls").stdout)
    check("no helper is left after the detach", wait_for(lambda: not helpers(), 5), helpers())


def helpers():
    out = subprocess.run(["pgrep", "-f", "term-adapter-local connect"], capture_output=True, text=True).stdout
    return [int(x) for x in out.split()]


if __name__ == "__main__":
    main(os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "term")
