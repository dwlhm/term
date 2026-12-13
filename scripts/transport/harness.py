"""What the transport checks (bridge_stream_test.py, kill_scope_test.py,
remote_test.py) share: a session core of their own, requests on a session
link, and checks.
"""
import os
import struct
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "..", "stress")]
import session_wire as sw  # noqa: E402

FORBIDDEN = 9
fails = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else ": " + str(detail)), flush=True)
    if not ok:
        fails.append(name)
    return bool(ok)


def ask(link, kind, body=b""):
    kind_got, _, p = link.answer(link.request(kind, body))
    if kind_got == sw.FAIL:
        return "fail", p[4]
    return kind_got, p[4:]


def spawn_body(argv):
    spec = sw._str(b"") + struct.pack("<I", len(argv)) + b"".join(sw._str(a.encode()) for a in argv)
    return spec + struct.pack("<I", 0) + sw._str(b"/tmp") + sw._size(80, 24) + struct.pack("<QQQI", 0, 0, 0, sw.MODEL_VERSION)


def wait_for(fn, timeout=5):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(0.05)
    return fn()


class Core:
    """A session core in a temp dir."""

    def __init__(self, term, prefix):
        self.term, self.work = term, tempfile.mkdtemp(prefix=prefix, dir="/tmp")
        self.ctl_bin = os.path.join(os.path.dirname(term), "termctl")
        self.termd_bin = os.path.join(os.path.dirname(term), "termd")
        self.env = dict(os.environ, TERM_SESSION_DIR=self.work + "/s", TERM_CORE_GRACE_MS="300")
        self.env.pop("TERM_SESSION_ID", None)

    def run(self, *args):
        return subprocess.run([self.term, *args], env=self.env, capture_output=True, text=True)

    def ctl(self, *args):
        return subprocess.run([self.ctl_bin, *args], env=self.env, capture_output=True, text=True)

    def daemon(self, *args):
        return subprocess.run([self.termd_bin, *args], env=self.env, capture_output=True, text=True)

    def session(self, *argv):
        return int(self.ctl("new", "--", *argv).stdout.strip())

    def close(self):
        for row in self.ctl("ls").stdout.split("\n")[1:]:
            if row.split():
                self.ctl("kill", row.split()[0])
        subprocess.run(["rm", "-rf", self.work])


def verdict():
    print("all passed" if not fails else "%d failed" % len(fails))
    sys.exit(1 if fails else 0)

