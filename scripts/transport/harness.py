"""What the transport real runs share (transport_test.py, ss37_test.py): a
session core of their own, the transport program with the reference
adapter (unix_adapter.py), parties that reach it, and checks.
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

FORBIDDEN = 9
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
    return bool(ok)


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


class Core:
    """A session core in a temp dir, with the transport program running."""

    def __init__(self, term, prefix):
        self.term, self.work = term, tempfile.mkdtemp(prefix=prefix, dir="/tmp")
        self.ctl_bin = os.path.join(os.path.dirname(term), "termctl")
        self.termd_bin = os.path.join(os.path.dirname(term), "termd")
        self.env = dict(os.environ, TERM_SESSION_DIR=self.work + "/s", TERM_CORE_GRACE_MS="300")
        self.env.pop("TERM_SESSION_ID", None)
        self.net, self.prog = self.work + "/net.sock", None

    def run(self, *args):
        return subprocess.run([self.term, *args], env=self.env, capture_output=True, text=True)

    def ctl(self, *args):
        return subprocess.run([self.ctl_bin, *args], env=self.env, capture_output=True, text=True)

    def daemon(self, *args):
        return subprocess.run([self.termd_bin, *args], env=self.env, capture_output=True, text=True)

    def session(self, *argv):
        return int(self.ctl("new", "--", *argv).stdout.strip())

    def serve(self):
        with open(self.work + "/tp.lua", "w") as f:
            f.write(PROGRAM % (os.path.join(HERE, "unix_adapter.py"), self.net))
        self.err = open(self.work + "/tp.err", "w")
        self.prog = subprocess.Popen([self.ctl_bin, "run", self.work + "/tp.lua"], env=self.env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=self.err)

    def close(self):
        if self.prog and self.prog.poll() is None:
            self.prog.kill()
        for row in self.ctl("ls").stdout.split("\n")[1:]:
            if row.split():
                self.ctl("kill", row.split()[0])
        for pid in adapter_pids(self.net):
            os.kill(pid, signal.SIGKILL)
        if self.prog:
            print(open(self.work + "/tp.err").read(), end="", file=sys.stderr)
        subprocess.run(["rm", "-rf", self.work])


def verdict():
    print("all passed" if not fails else "%d failed" % len(fails))
    sys.exit(1 if fails else 0)

