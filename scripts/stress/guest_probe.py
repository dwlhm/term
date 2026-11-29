"""A process for tests of the core's guests (G-L3): a connection to the core
from a process of its own, driven by lines on stdin, answering on stdout.
A guest is registered before its processes connect, so it connects on
request.

  python3 -I guest_probe.py <core.sock>
  connect                 opens the connection; answers "connected"
  raw <kind> <hex body>   one channel 0 request; answers "ok <kind> <hex>" or "fail <code>"
  spawn                   starts a probe of its own below this one; answers "pid <n>"
  child <line>            hands <line> to that probe; relays its answer
  quit                    (or EOF) ends this probe and the one below it

It prints "ready <pid>" at start. The core sees this process as the
connection's pid, and a child probe as a process below it.
"""
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import session_wire as sw  # noqa: E402


def _say(text):
    sys.stdout.write(text + "\n")
    sys.stdout.flush()


class Probe:
    def __init__(self, sock):
        self.sock, self.link, self.child = sock, None, None

    def raw(self, kind, body):
        if self.link is None:
            return "err not connected"
        f = self.link.answer(self.link.request(kind, body))
        payload = f[2][4:]
        if f[0] == sw.FAIL:
            return "fail %d" % payload[0]
        return "ok %d %s" % (f[0], payload.hex())

    def spawn(self):
        argv = [sys.executable, "-I", os.path.abspath(__file__), self.sock]
        self.child = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.child.stdout.readline()  # its "ready" line
        return "pid %d" % self.child.pid

    def ask_child(self, line):
        if self.child is None:
            return "err no child"
        self.child.stdin.write(line + "\n")
        self.child.stdin.flush()
        return self.child.stdout.readline().strip()

    def handle(self, line):
        words = line.split()
        if not words:
            return None
        if words[0] == "connect":
            self.link = sw.Link(self.sock)
            return "connected"
        if words[0] == "raw":
            return self.raw(int(words[1]), bytes.fromhex(words[2] if len(words) > 2 else ""))
        if words[0] == "spawn":
            return self.spawn()
        if words[0] == "child":
            return self.ask_child(line[len("child "):])
        return "err unknown command"

    def close(self):
        if self.child is not None:
            self.child.stdin.close()
            self.child.wait()
        if self.link is not None:
            self.link.close()


def main():
    probe = Probe(sys.argv[1])
    _say("ready %d" % os.getpid())
    for line in sys.stdin:
        if line.strip() == "quit":
            break
        answer = probe.handle(line.strip())
        if answer is not None:
            _say(answer)
    probe.close()


main()
