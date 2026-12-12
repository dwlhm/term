"""Real run of termbridge pairing between two nodes on one machine (spec doc
"Term core Spec v0", tab "termbridge riset", decisions 3 and 7):

    python3 -I scripts/transport/pair_test.py [path/to/bin]

Node A runs `termbridge pair b -- <adapter>`, where the adapter is B's
`termbridge pair-accept a`; B's human runs `termbridge pair-wait a` in a
terminal of its own. Each side runs under a pty, the terminal its code
and question go to. Checks: both terminals show one code, and after both
say y each side pins the other's key and a link comes up; a no on one side
pins nothing on either; pair-accept with no pair-wait fails and says so; a
pinned name needs --replace; pair-wait times out; a second pair-wait for
one name is refused.
Exit 0 when every check passes.
"""
import json
import os
import pty
import re
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time

fails = []
CODE = re.compile(rb"code:\s+(\d{4}-\d{4}-\d{4})")


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else ": " + str(detail)), flush=True)
    if not ok:
        fails.append(name)
    return bool(ok)


class Node:
    def __init__(self, bin_dir, work, tag):
        self.bin, self.tag = bin_dir, tag
        root = os.path.join(work, tag)
        os.makedirs(os.path.join(root, "tmp"))
        self.env = dict(os.environ, XDG_CONFIG_HOME=os.path.join(root, "cfg"), TERM_SESSION_DIR=os.path.join(root, "s"),
                        TMPDIR=os.path.join(root, "tmp"))
        self.env.pop("TERM_SESSION_ID", None)

    def tb(self, *args):
        return subprocess.run([os.path.join(self.bin, "termbridge"), *args], env=self.env, capture_output=True,
                              text=True, timeout=30)

    def key(self):
        return self.tb("id").stdout.split("\n")[0]

    def pins(self):
        return {p["name"]: p.get("key") for p in json.loads(self.tb("peer", "ls", "--json").stdout or "[]")}

    def argv(self, *args):
        env = ["env"] + ["%s=%s" % (k, self.env[k]) for k in ("XDG_CONFIG_HOME", "TERM_SESSION_DIR", "TMPDIR")]
        return env + [os.path.join(self.bin, "termbridge"), *args]


class Tty:
    """A process with a terminal of its own."""

    def __init__(self, argv, env):
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.execvpe(argv[0], argv, env)
        self.out = b""
        self.code = None

    def read_until(self, pattern, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            m = re.search(pattern, self.out)
            if m:
                return m
            r, _, _ = select.select([self.fd], [], [], 0.1)
            if r:
                try:
                    chunk = os.read(self.fd, 4096)
                except OSError:
                    break
                if not chunk:
                    break
                self.out += chunk
        return re.search(pattern, self.out)

    def say(self, text):
        os.write(self.fd, text.encode())

    def wait(self, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            pid, status = os.waitpid(self.pid, os.WNOHANG)
            if pid:
                self.read_until(rb"\Z", 0.2)
                return os.waitstatus_to_exitcode(status)
            self.read_until(rb"(?!)", 0.1)  # keep draining the terminal
        os.kill(self.pid, signal.SIGKILL)
        os.waitpid(self.pid, 0)
        return None


# An adapter whose A-to-B direction is slow (each chunk waits): A's last
# message is still on its way when A is done, as over a slow network.
SLOW = ("import sys, time\n"
        "while True:\n"
        "    b = sys.stdin.buffer.read1(65536)\n"
        "    if not b:\n"
        "        break\n"
        "    time.sleep(0.4)\n"
        "    sys.stdout.buffer.write(b)\n"
        "    sys.stdout.buffer.flush()\n")


def slow(argv):
    return ["/bin/sh", "-c", 'python3 -I -c "$0" | "$@"', SLOW, *argv]


def pairing(a, b, a_name, b_name, a_answer, b_answer, adapter=None):
    """A pairs with B; returns (A's exit, B's exit, A's code, B's code, A's tty text, B's)."""
    wait = Tty(b.argv("pair-wait", b_name, "--timeout", "60"), b.env)
    wait.read_until(rb"waiting", 10)
    argv = (adapter or (lambda x: x))(b.argv("pair-accept", b_name))
    pair = Tty(a.argv("pair", a_name, "--timeout", "60", "--", *argv), a.env)
    ca, cb = pair.read_until(CODE), wait.read_until(CODE)
    if ca:
        pair.say(a_answer + "\n")
    if cb:
        wait.say(b_answer + "\n")
    ea, eb = pair.wait(), wait.wait()
    return ea, eb, ca and ca.group(1), cb and cb.group(1), pair.out, wait.out


def main(bin_dir):
    work = tempfile.mkdtemp(prefix="tqpr", dir="/tmp")
    a, b, c, d = (Node(bin_dir, work, t) for t in "abcd")
    try:
        ka, kb = a.key(), b.key()
        ea, eb, ca, cb, out_a, out_b = pairing(a, b, "b", "a", "y", "y")
        check("both terminals show a code", bool(ca and cb), (out_a[-300:], out_b[-300:]))
        check("the same code", ca is not None and ca == cb, (ca, cb))
        check("both sides end 0 after two yes", ea == 0 and eb == 0, (ea, eb, out_a[-300:], out_b[-300:]))
        check("A pinned B's key as b", a.pins().get("b") == kb, a.pins())
        check("B pinned A's key as a", b.pins().get("a") == ka, b.pins())
        link = subprocess.Popen(a.argv("link", "b", "--", *b.argv("accept", "--peer", "a")), env=a.env,
                                stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, start_new_session=True)
        sock = os.path.join(a.env["TERM_SESSION_DIR"], "peers", "b.sock")
        end = time.time() + 10
        while time.time() < end and not os.path.exists(sock):
            time.sleep(0.05)
        check("the pins make a link", os.path.exists(sock), link.poll())
        link.terminate()
        link.wait(10)

        ea, eb, ca, cb, out_a, out_b = pairing(c, d, "d", "c", "y", "y", adapter=slow)
        check("over a slow adapter both sides still end 0 (A lets its last message through)",
              ca is not None and ea == 0 and eb == 0, (ea, eb, out_a[-300:], out_b[-300:]))
        check("and both pin", "d" in c.pins() and "c" in d.pins(), (c.pins(), d.pins()))
        c.tb("peer", "rm", "d")
        d.tb("peer", "rm", "c")

        ec, ed, cc, cd, out_c, out_d = pairing(c, d, "d", "c", "n", "y")
        check("the codes were shown and the same", cc is not None and cc == cd, (cc, cd))
        check("a no on one side ends both with 1", cc is not None and ec == 1 and ed == 1,
              (ec, ed, out_c[-300:], out_d[-300:]))
        check("the side that said no names m.mismatched_sas", b"m.mismatched_sas" in out_c, out_c[-300:])
        check("and nothing is pinned on either side", "d" not in c.pins() and "c" not in d.pins(), (c.pins(), d.pins()))

        lone = Tty(c.argv("pair", "x", "--timeout", "20", "--", *d.argv("pair-accept", "x")), c.env)
        code = lone.wait()
        check("pair-accept with no pair-wait fails", code == 1, (code, lone.out[-300:]))
        check("and says to run pair-wait", b"no termbridge pair-wait x is waiting" in lone.out, lone.out[-300:])

        again = Tty(a.argv("pair", "b", "--", "true"), a.env)
        code = again.wait()
        check("a pinned name needs --replace", code == 1 and b"--replace" in again.out, (code, again.out[-200:]))

        late = Tty(d.argv("pair-wait", "y", "--timeout", "1"), d.env)
        late.read_until(rb"waiting", 5)
        twice = Tty(d.argv("pair-wait", "y", "--timeout", "1"), d.env)
        code2 = twice.wait()
        check("a second pair-wait for one name is refused", code2 == 1 and b"holds this name" in twice.out,
              (code2, twice.out[-200:]))
        code = late.wait()
        check("pair-wait times out", code == 1 and b"nobody came" in late.out, (code, late.out[-200:]))
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print("all passed" if not fails else "%d failed" % len(fails))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "bin"))
