"""Real run of termbridge link / accept between two nodes on one machine
(spec doc "Term core Spec v0", tab termbridge: laws R1, R2, R3, R5):

    python3 -I scripts/transport/termbridge_test.py [path/to/bin]

Node A and node B each have a config dir (identity, pins, grants) and a
session dir (core, peers/). A runs `termbridge link b -- <adapter>`, where
the adapter is B's `termbridge accept --peer a` (env sets B's dirs). A
reaches B with `termctl --peer b`, B reaches A with `termctl --peer a`.
Checks:
  R1  a key that is not the pinned one ends the link with Key_Mismatch on
      either side, and B's core is never started (no stream reached it);
  R2  without grants/a.lua on B every request from A is Forbidden, while B
      reaches A under A's grant for b;
  R3  with a grant, A gets exactly it on B, acting as principal a, Remote;
  R5  when the adapter dies, A's link ends, its socket is gone, a client
      waiting on the link sees the end, no termbridge or bridge-stream is
      left; a socket a dead link left is taken over by the next link;
      SIGTERM or SIGINT ends the link in order on both sides (exit 0, both
      sockets gone), a signal before the link is up ends it at once, and an
      adapter group that ignores SIGTERM is killed after STOP_GRACE.
  control (slice R9)  ls/status show the link on both sides through
      peers/<name>.ctl; unlink ends it in order; peer rm, or a pin
      replaced, ends a live link to that name, also one whose handshake
      ran while the pin went; a killed link's control socket lists nothing.
Exit 0 when every check passes.
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

fails = []
GRANT = 'return term.define {\n  allow = {\n    observe = {sessions = {%d}, expiry = "1h"},\n  },\n}\n'
EXIT_FORBIDDEN = 5
GRACE_S = 1  # adapter.rs STOP_GRACE, link.rs CHILD_GRACE


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else ": " + str(detail)), flush=True)
    if not ok:
        fails.append(name)
    return bool(ok)


def wait_for(fn, timeout=5):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(0.05)
    return fn()


class Node:
    def __init__(self, bin_dir, work, tag):
        self.bin, self.root = bin_dir, os.path.join(work, tag)
        os.makedirs(os.path.join(self.root, "tmp"))
        self.env = dict(os.environ, XDG_CONFIG_HOME=os.path.join(self.root, "cfg"),
                        TERM_SESSION_DIR=os.path.join(self.root, "s"), TMPDIR=os.path.join(self.root, "tmp"),
                        TERM_CORE_GRACE_MS="300")
        self.env.pop("TERM_SESSION_ID", None)
        self.env.pop("TERM_PEER", None)

    def run(self, prog, *args, timeout=20):
        return subprocess.run([os.path.join(self.bin, prog), *args], env=self.env, capture_output=True, text=True,
                              timeout=timeout)

    def key(self):
        return self.run("term-bridge", "id").stdout.split("\n")[0]

    def sock(self, peer):
        return os.path.join(self.env["TERM_SESSION_DIR"], "peers", peer + ".sock")

    def grant(self, peer, text):
        d = os.path.join(self.env["XDG_CONFIG_HOME"], "term", "grants")
        os.makedirs(d, mode=0o700, exist_ok=True)
        os.chmod(d, 0o700)
        path = os.path.join(d, peer + ".lua")
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o600)

    def core_running(self):
        return json.loads(self.run("termctl", "status", "--json").stdout).get("running") is True

    def accept_argv(self, peer):
        env = ["env"] + ["%s=%s" % (k, self.env[k]) for k in ("XDG_CONFIG_HOME", "TERM_SESSION_DIR", "TMPDIR")]
        return env + [os.path.join(self.bin, "term-bridge"), "accept", "--peer", peer]

    def stop(self):
        self.run("termctl", "daemon", "stop", "--all")


def link(a, b, adapter=None):
    """A's `term-bridge link b`; the adapter is B's accept unless given."""
    argv = adapter if adapter is not None else b.accept_argv("a")
    return subprocess.Popen([os.path.join(a.bin, "term-bridge"), "link", "b", "--", *argv], env=a.env,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)


def gone(pgid):
    try:
        os.killpg(pgid, 0)
        return False
    except ProcessLookupError:
        return True


def up(a, b):
    p = link(a, b)
    ok = wait_for(lambda: os.path.exists(a.sock("b")) and os.path.exists(b.sock("a")), 10)
    return p, ok


def leftovers(work):
    out = subprocess.run(["pgrep", "-fl", "term-bridge|bridge-stream"], capture_output=True, text=True).stdout
    return [l for l in out.splitlines() if work in l]


def ended(p, timeout=20):
    """(returncode, stderr) of a link that must end; (None, why) when it stays up."""
    try:
        _, err = p.communicate(timeout=timeout)
        return p.returncode, err
    except subprocess.TimeoutExpired:
        if p.poll() is not None:  # it exited, but something it started holds its stderr
            return p.returncode, "its stderr stayed open: something the link started outlived it"
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            p.kill()
        p.wait()
        return None, "the link stayed up"


def r1(a, b, stranger, work):
    ka, kb = a.key(), b.key()
    a.run("term-bridge", "peer", "add", "b", stranger.key())
    b.run("term-bridge", "peer", "add", "a", ka)
    code, err = ended(link(a, b))
    check("R1 an acceptor that is not A's pin: A's link fails", code == 1, (code, err))
    check("R1 and says Key_Mismatch", "Key_Mismatch" in err, err)
    check("R1 no socket on either side", not os.path.exists(a.sock("b")) and not os.path.exists(b.sock("a")))
    a.run("term-bridge", "peer", "add", "b", kb, "--replace")
    b.run("term-bridge", "peer", "add", "a", stranger.key(), "--replace")
    code, err = ended(link(a, b))
    check("R1 a dialer that is not B's pin: the link fails", code == 1, (code, err))
    check("R1 B says Key_Mismatch", "Key_Mismatch" in err, err)
    check("R1 B's core was never reached", not b.core_running())
    b.run("term-bridge", "peer", "add", "a", ka, "--replace")
    check("R1 nothing left running", wait_for(lambda: not leftovers(work), 3), leftovers(work))


def r2_r3(a, b, work):
    script = "read x; sleep 300"
    s1 = int(b.run("termctl", "new", "--", "/bin/sh", "-c", script).stdout.strip())
    s2 = int(b.run("termctl", "new", "--", "/bin/sh", "-c", script).stdout.strip())
    a.run("termctl", "new", "--", "/bin/sh", "-c", script)
    a.grant("b", GRANT % 1)  # B may observe A's session 1
    p, ok = up(a, b)
    if not check("the link comes up (both sockets)", ok, p.poll()):
        p.kill()
        return
    ls = a.run("termctl", "--peer", "b", "ls")
    check("R2 without a grant A lists nothing on B", ls.returncode == 0 and str(s1) not in ls.stdout.split("\n", 1)[-1],
          ls.stdout + ls.stderr)
    r = a.run("termctl", "--peer", "b", str(s1), "read")
    check("R2 and may not read", r.returncode == EXIT_FORBIDDEN, (r.returncode, r.stderr))
    r = a.run("termctl", "--peer", "b", "new", "--", "/bin/true")
    check("R2 or create", r.returncode == EXIT_FORBIDDEN, (r.returncode, r.stderr))
    ls = b.run("termctl", "--peer", "a", "ls")
    check("R2 the other way runs under A's grant for b", ls.returncode == 0 and "\n1 " in "\n" + ls.stdout.split("\n", 1)[-1],
          ls.stdout + ls.stderr)

    b.grant("a", GRANT % s1)
    r = a.run("termctl", "--peer", "b", str(s1), "read")
    check("R3 with a grant A reads the granted session", r.returncode == 0, (r.returncode, r.stderr))
    r = a.run("termctl", "--peer", "b", str(s2), "read")
    check("R3 not another one", r.returncode == EXIT_FORBIDDEN, (r.returncode, r.stderr))
    log = [json.loads(l) for l in b.run("termctl", "grant", "log", "--json").stdout.splitlines() if l.strip()]
    check("R3 B's audit names principal a, Remote",
          any(e.get("event") == "narrow" and e.get("principal") == "a" and e.get("remote") for e in log), log[-3:])

    # R5: a client waits on the link; the adapter dies
    waiter = subprocess.Popen([os.path.join(a.bin, "termctl"), "--peer", "b", str(s1), "read", "--until", "text:never",
                               "-t", "60"], env=a.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    time.sleep(0.5)
    # the adapter is the link's child (env exec-ed into termbridge accept)
    accept = subprocess.run(["pgrep", "-P", str(p.pid)], capture_output=True, text=True).stdout.split()
    for pid in accept:
        os.kill(int(pid), signal.SIGKILL)
    check("R5 the adapter was found and killed", len(accept) == 1, accept)
    check("R5 A's link ends", wait_for(lambda: p.poll() is not None, 5), p.poll())
    check("R5 A's socket is gone", not os.path.exists(a.sock("b")))
    check("R5 the waiting client sees the end", wait_for(lambda: waiter.poll() is not None, 5) and waiter.returncode != 0,
          waiter.poll())
    time.sleep(GRACE_S + 0.5)
    check("R5 no termbridge or bridge-stream is left", not leftovers(work), leftovers(work))
    check("R5 B's socket stayed behind (its accept was SIGKILLed)", os.path.exists(b.sock("a")))
    p, ok = up(a, b)
    check("R5 the next link takes over the socket a dead link left", ok)
    p.terminate()
    p.wait(10)


def signals(a, b, work):
    s1 = int(b.run("termctl", "new", "--", "/bin/sh", "-c", "read x; sleep 300").stdout.strip())
    b.grant("a", GRANT % s1)
    for sig, name in ((signal.SIGTERM, "SIGTERM"), (signal.SIGINT, "SIGINT")):
        p, ok = up(a, b)
        if not check("%s: the link comes up" % name, ok):
            p.kill()
            continue
        waiter = subprocess.Popen([os.path.join(a.bin, "termctl"), "--peer", "b", str(s1), "read", "--until",
                                   "text:never", "-t", "60"], env=a.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        time.sleep(0.5)
        p.send_signal(sig)
        code, err = ended(p, 10)
        check("%s ends A's link in order (exit 0)" % name, code == 0, (code, err))
        check("%s: A's socket is gone" % name, not os.path.exists(a.sock("b")))
        check("%s: B's accept ended in order too (its socket is gone)" % name,
              wait_for(lambda: not os.path.exists(b.sock("a")), 5))
        check("%s: the waiting client sees the end" % name, wait_for(lambda w=waiter: w.poll() is not None, 5))
        time.sleep(GRACE_S + 0.5)
        check("%s: nothing is left" % name, not leftovers(work), leftovers(work))

    p = link(a, b, adapter=["sleep", "30"])
    time.sleep(0.5)
    kids = subprocess.run(["pgrep", "-P", str(p.pid)], capture_output=True, text=True).stdout.split()
    p.send_signal(signal.SIGTERM)
    code, err = ended(p, 10)
    check("a signal before the link is up ends it at once (exit 1)", code == 1 and "before the link was up" in err,
          (code, err))
    check("and its adapter group is gone", bool(kids) and wait_for(lambda: gone(int(kids[0])), 3), kids)

    stubborn = ["/bin/sh", "-c", 'trap "" TERM; "$@"; sleep 30', "adapter", *b.accept_argv("a")]
    p = link(a, b, adapter=stubborn)
    if not check("an adapter that ignores SIGTERM links", wait_for(lambda: os.path.exists(a.sock("b")), 10)):
        p.kill()
        return
    kids = subprocess.run(["pgrep", "-P", str(p.pid)], capture_output=True, text=True).stdout.split()
    start = time.time()
    p.send_signal(signal.SIGTERM)
    code, err = ended(p, 15)
    took = time.time() - start
    check("its link ends in order", code == 0, (code, err))
    check("after the group's grace (%.2f s)" % took, took >= GRACE_S - 0.1, took)
    check("and the group is killed", bool(kids) and gone(int(kids[0])), kids)


def ctl(node, peer):
    return os.path.join(node.env["TERM_SESSION_DIR"], "peers", peer + ".ctl")


def control(a, b, stranger, work):
    ka, kb = a.key(), b.key()
    p, ok = up(a, b)
    if not check("control: the link comes up", ok, p.poll()):
        p.kill()
        return
    try:
        la = json.loads(a.run("term-bridge", "ls", "--json").stdout or "null")
        lb = json.loads(b.run("term-bridge", "ls", "--json").stdout or "null")
    except ValueError as e:
        la = lb = str(e)
    check("ls on A shows the link to b, dialer, with b's key",
          isinstance(la, list) and len(la) == 1 and la[0]["peer"] == "b" and la[0]["role"] == "dialer"
          and la[0]["key"] == kb and la[0]["pid"] == p.pid, la)
    check("ls on B shows the link to a, acceptor",
          isinstance(lb, list) and len(lb) == 1 and lb[0]["peer"] == "a" and lb[0]["role"] == "acceptor"
          and lb[0]["key"] == ka, lb)
    waiter = subprocess.Popen([os.path.join(a.bin, "termctl"), "--peer", "b", "ls"], env=a.env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    st = a.run("term-bridge", "status", "b")
    check("status b says dialer, in text", st.returncode == 0 and st.stdout.startswith("b\tdialer"), st.stdout + st.stderr)
    waiter.wait(10)
    r = a.run("term-bridge", "status", "--json")
    check("status without a name lists every link", r.returncode == 0 and json.loads(r.stdout or "[]") == la,
          (r.stdout, la))
    r = a.run("term-bridge", "status", "nobody")
    check("status of a name with no link fails", r.returncode == 1 and "no live link" in r.stderr, (r.returncode, r.stderr))
    r = a.run("term-bridge", "unlink", "b")
    check("unlink b says so", r.returncode == 0 and "unlinked b" in r.stdout, (r.returncode, r.stdout, r.stderr))
    code, err = ended(p, 10)
    check("unlink ends the link in order (exit 0)", code == 0, (code, err))
    check("unlink: both sockets and both control sockets are gone",
          not any(os.path.exists(x) for x in (a.sock("b"), b.sock("a"), ctl(a, "b"))) and
          wait_for(lambda: not os.path.exists(ctl(b, "a")), 5))
    r = a.run("term-bridge", "unlink", "b")
    check("unlink with no link fails", r.returncode == 1 and "no live link" in r.stderr, (r.returncode, r.stderr))

    p, ok = up(a, b)
    check("peer rm: the link comes up", ok)
    r = b.run("term-bridge", "peer", "rm", "a")
    check("peer rm on B ends the live link to a", r.returncode == 0 and "ended the live link to a" in r.stdout,
          (r.returncode, r.stdout, r.stderr))
    code, err = ended(p, 10)
    check("and A's link ends in order (exit 0)", code == 0, (code, err))
    check("peer rm: no socket on either side", not os.path.exists(a.sock("b")) and not os.path.exists(b.sock("a")))
    b.run("term-bridge", "peer", "add", "a", ka)

    p, ok = up(a, b)
    check("replace: the link comes up", ok)
    r = a.run("term-bridge", "peer", "add", "b", stranger.key(), "--replace")
    check("a pin replaced on A ends the live link to b", r.returncode == 0 and "ended the live link to b" in r.stdout,
          (r.returncode, r.stdout, r.stderr))
    code, err = ended(p, 10)
    check("replace: the link ended", code == 0, (code, err))
    a.run("term-bridge", "peer", "add", "b", kb, "--replace")

    slow = ["/bin/sh", "-c", 'sleep 1; exec "$@"', "adapter", *b.accept_argv("a")]
    p = link(a, b, adapter=slow)
    time.sleep(0.2)
    r = a.run("term-bridge", "peer", "rm", "b")
    check("peer rm while the link is still coming up: no live link yet", r.returncode == 0 and "ended" not in r.stdout,
          (r.returncode, r.stdout, r.stderr))
    code, err = ended(p, 10)
    check("that link is refused once up (no longer pinned)", code == 1 and "no longer pinned" in err, (code, err))
    check("and leaves no socket", not os.path.exists(a.sock("b")) and not os.path.exists(ctl(a, "b")))
    a.run("term-bridge", "peer", "add", "b", kb)

    p, ok = up(a, b)
    check("killed: the link comes up", ok)
    os.killpg(p.pid, signal.SIGKILL)
    p.wait()
    check("killed: its control socket stayed behind", os.path.exists(ctl(a, "b")))
    r = a.run("term-bridge", "ls")
    check("ls lists no link for it", r.returncode == 0 and r.stdout.strip() == "no live links", (r.returncode, r.stdout))
    r = a.run("term-bridge", "status", "b")
    check("status says no live link", r.returncode == 1, (r.returncode, r.stderr))
    time.sleep(GRACE_S + 0.5)
    for pid in [l.split()[0] for l in leftovers(work)]:
        os.kill(int(pid), signal.SIGKILL)


def main(bin_dir):
    work = tempfile.mkdtemp(prefix="tqtb", dir="/tmp")  # short: socket paths
    a, b, stranger = Node(bin_dir, work, "a"), Node(bin_dir, work, "b"), Node(bin_dir, work, "x")
    try:
        r1(a, b, stranger, work)
        r2_r3(a, b, work)
        signals(a, b, work)
        control(a, b, stranger, work)
    finally:
        for n in (a, b):
            n.stop()
        for pid in [l.split()[0] for l in leftovers(work)]:
            os.kill(int(pid), signal.SIGKILL)
        shutil.rmtree(work, ignore_errors=True)
    print("all passed" if not fails else "%d failed" % len(fails))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "bin"))
