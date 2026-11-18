"""Real run of term.transport with the reference adapter (unix_adapter.py):

    python3 -I scripts/transport/transport_test.py [path/to/term]

In a session core of its own: a transport program lets parties in through
the adapter; each speaks the session link on its own connection, held by
the core to its grant. Checks what an observer and a controller may do, a
refused party, `term client ls`, kill -9 of the adapter (it is started
again; its parties were dropped, new ones get in), and ^C of the program
(the adapter and its channels go; the core and its sessions stay).
"""
import os
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "..", "stress")]
import session_wire as sw  # noqa: E402

FORBIDDEN, CLIENTS = 9, 117
PROGRAM = """local transport = require "term.transport"
return term.program { name = "tp", main = function(p)
  transport.serve(p, {
    run = { "python3", "-I", %r, "--listen", %r },
    backoff = { min = 0.2, max = 1, healthy = 30 },
    principal = function(claim)
      if claim == "mallory" then return nil, "unknown party" end
      if claim == "boom" then error("no key for boom") end
      return "test:" .. claim
    end,
    grant = function(principal)
      if principal == "test:bob" then return { mode = "control", create = true } end
      return { mode = "observe" }
    end,
  })
end }
"""
fails = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else ": " + str(detail)), flush=True)
    if not ok:
        fails.append(name)


def party(path, claim, timeout=5):
    """(link, None) when let in, (None, why) when refused."""
    deadline = time.time() + timeout
    while True:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            s.connect(path)
            break
        except OSError:
            s.close()
            if time.time() > deadline:
                raise
            time.sleep(0.05)
    s.sendall(claim + b"\n")
    s.settimeout(0.5)
    try:
        first = s.recv(256, socket.MSG_PEEK)
    except socket.timeout:
        first = None  # let in: the core says nothing first
    if first and first.startswith(b"refused"):
        return None, first.decode().strip()
    return sw.Link.over(s.detach()), None


def ask(link, kind, body=b""):
    kind_got, _, p = link.answer(link.request(kind, body))
    if kind_got == sw.FAIL:
        return "fail", p[4]
    return kind_got, p[4:]


def spawn_body(argv):
    spec = sw._str(b"") + struct.pack("<I", len(argv)) + b"".join(sw._str(a.encode()) for a in argv)
    return spec + struct.pack("<I", 0) + sw._str(b"/tmp") + sw._size(80, 24) + struct.pack("<QQQI", 0, 0, 0, sw.MODEL_VERSION)


def adapter_pids(path):
    out = subprocess.run(["pgrep", "-f", "unix_adapter.py --listen " + path], capture_output=True, text=True).stdout
    return [int(x) for x in out.split()]


def wait_for(fn, timeout=5):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(0.05)
    return fn()


def main(term):
    work = tempfile.mkdtemp(prefix="tpt-", dir="/tmp")
    env = dict(os.environ, TERM_SESSION_DIR=work + "/s", TERM_CORE_GRACE_MS="300")
    env.pop("TERM_SESSION_ID", None)
    net = work + "/net.sock"
    run = lambda *a: subprocess.run([term, *a], env=env, capture_output=True, text=True)  # noqa: E731
    local = run("session", "new", "--", "/bin/sleep", "300").stdout.strip()
    with open(work + "/tp.lua", "w") as f:
        f.write(PROGRAM % (os.path.join(HERE, "unix_adapter.py"), net))
    prog = subprocess.Popen([term, "run", work + "/tp.lua"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=open(work + "/tp.err", "w"))
    try:
        scenario(run, net, int(local), prog)
        crash_loop(term, env, work)
    finally:
        if prog.poll() is None:
            prog.kill()
        for sid in run("session", "ls").stdout.split("\n")[1:]:
            if sid.split():
                run("session", "kill", sid.split()[0])
        for pid in adapter_pids(net):
            os.kill(pid, signal.SIGKILL)
        print(open(work + "/tp.err").read(), end="", file=sys.stderr)
        subprocess.run(["rm", "-rf", work])
    print("all passed" if not fails else "%d failed" % len(fails))
    sys.exit(1 if fails else 0)


def scenario(run, net, local, prog):
    alice, why = party(net, b"alice")
    check("alice is let in", alice is not None, why)
    kind, p = ask(alice, sw.LIST)
    check("alice lists the local session", kind == sw.SESSIONS and struct.unpack_from("<I", p)[0] == 1, (kind, p[:8]))
    check("alice reads it", ask(alice, sw.READ, struct.pack("<II?", local, 0, False))[0] == sw.TEXT)
    check("alice (observe) may not send", ask(alice, sw.SEND, struct.pack("<I", local) + b"x") == ("fail", FORBIDDEN))
    check("alice may not create", ask(alice, sw.CREATE, spawn_body(["/bin/true"])) == ("fail", FORBIDDEN))
    bob, why = party(net, b"bob")
    check("bob is let in", bob is not None, why)
    kind, p = ask(bob, sw.CREATE, spawn_body(["/bin/sleep", "300"]))
    own = struct.unpack_from("<I", p)[0] if kind == sw.ATTACHED else 0
    check("bob (control, create) creates a session", own > 0, (kind, p[:8]))
    check("bob may not kill the local session", ask(bob, sw.KILL, struct.pack("<I", local)) == ("fail", FORBIDDEN))
    check("bob kills his own", own > 0 and ask(bob, sw.KILL, struct.pack("<I", own))[0] == sw.OK)
    _, why = party(net, b"mallory")
    check("mallory is refused with the reason", why == "refused: unknown party", why)
    _, why = party(net, b"boom")
    check("a failing principal hook refuses", why is not None and "no key for boom" in why, why)
    ls = run("client", "ls").stdout
    check("term client ls shows the principals", "test:alice" in ls and "test:bob" in ls, ls)
    first = adapter_pids(net)
    check("one adapter runs", len(first) == 1, first)
    os.kill(first[0], signal.SIGKILL)
    try:
        ask(alice, sw.LIST)
        check("alice's channel went with the adapter", False)
    except (EOFError, RuntimeError, OSError):
        check("alice's channel went with the adapter", True)
    again = wait_for(lambda: [p for p in adapter_pids(net) if p not in first])
    check("the adapter is started again", len(again) == 1, again)
    carol, why = party(net, b"carol")
    check("a new party gets in after the restart", carol is not None and ask(carol, sw.LIST)[0] == sw.SESSIONS, why)
    prog.send_signal(signal.SIGINT)
    try:
        code = prog.wait(10)
    except subprocess.TimeoutExpired:
        code = None
    check("^C ends the program as cancelled (5)", code == 5, code)
    check("its adapter is gone", wait_for(lambda: not adapter_pids(net)), adapter_pids(net))
    try:
        ask(carol, sw.LIST)
        check("carol's channel is gone", False)
    except (EOFError, RuntimeError, OSError):
        check("carol's channel is gone", True)
    check("the core and the local session stay", str(local) in run("session", "ls").stdout)


CRASHING = """local transport = require "term.transport"
return term.program { name = "crash", main = function(p)
  transport.serve(p, { run = { "term-adapter-that-is-not-there" }, backoff = { min = 0.1, max = 0.4 },
    principal = function() end, grant = function() end })
end }
"""


def crash_loop(term, env, work):
    """An adapter that cannot start is started again, waiting longer each time up to backoff.max."""
    with open(work + "/crash.lua", "w") as f:
        f.write(CRASHING)
    prog = subprocess.Popen([term, "run", work + "/crash.lua"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    time.sleep(1.6)
    prog.send_signal(signal.SIGINT)
    err = prog.communicate(timeout=10)[1]
    delays = [line.rsplit(" ", 1)[1] for line in err.splitlines() if "starting it again" in line]
    check("a crash loop backs off (0.1, 0.2, 0.4, then 0.4)", delays[:4] == ["0.1s", "0.2s", "0.4s", "0.4s"], err)
    check("it says how the adapter ended (exit 127: not found)", "exited with 127" in err, err)
    check("^C stops it as cancelled", prog.returncode == 5, prog.returncode)


if __name__ == "__main__":
    main(os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "term")
