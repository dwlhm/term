"""A reference adapter for term.transport: the "network" is a unix socket.

    python3 unix_adapter.py --listen PATH

A party connects to PATH and writes one line: what it claims to be. Let in,
its connection is joined to the session link term hands over (the party then
speaks the session link past HELLO, docs/PROTOCOL.md); turned away, it reads
"refused: <reason>\\n" and is closed. Run by term.transport (control channel
on fd 3, control.py); it ends when term closes that channel.
"""
import argparse
import os
import selectors
import socket
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # -I does not add it
from control import Control  # noqa: E402

CLAIM_MAX = 4096


def log(*a):
    print("unix_adapter:", *a, file=sys.stderr, flush=True)


class Adapter:
    def __init__(self, path):
        self.ctl = Control()
        self.sel = selectors.DefaultSelector()
        if os.path.exists(path):
            os.unlink(path)
        self.lsn = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.lsn.bind(path)
        self.lsn.listen(64)
        self.sel.register(self.lsn, selectors.EVENT_READ, self.accept)
        self.sel.register(self.ctl, selectors.EVENT_READ, self.control)
        self.next_id, self.claiming, self.waiting, self.peer = 1, {}, {}, {}

    def accept(self, _):
        conn, _ = self.lsn.accept()
        self.claiming[conn] = bytearray()
        self.sel.register(conn, selectors.EVENT_READ, self.claim)

    def claim(self, conn):
        data = conn.recv(CLAIM_MAX + 1)
        buf = self.claiming[conn]
        buf += data
        if b"\n" not in buf and data and len(buf) <= CLAIM_MAX:
            return
        self.sel.unregister(conn)
        del self.claiming[conn]
        line = bytes(buf).split(b"\n", 1)[0]
        if not data or len(line) > CLAIM_MAX:
            conn.close()
            return
        pid, self.next_id = self.next_id, self.next_id + 1
        self.waiting[pid] = conn
        self.ctl.open((pid, line))

    def control(self, _):
        if not self.ctl.read():
            log("term closed the control channel")
            sys.exit(0)
        for a in self.ctl.answers():
            conn = self.waiting.pop(a[1], None)
            if a[0] == "refuse":
                if conn:
                    conn.sendall(("refused: %s\n" % a[2]).encode())
                    conn.close()
                continue
            link = socket.socket(fileno=a[4])
            link.setblocking(True)
            if conn is None:
                link.close()
                continue
            self.join(conn, link)

    def join(self, a, b):
        self.peer[a], self.peer[b] = b, a
        self.sel.register(a, selectors.EVENT_READ, self.copy)
        self.sel.register(b, selectors.EVENT_READ, self.copy)

    def copy(self, src):
        dst = self.peer[src]
        try:
            data = src.recv(1 << 16)
            if data:
                dst.sendall(data)
                return
        except OSError:
            pass
        for s in (src, dst):
            self.sel.unregister(s)
            del self.peer[s]
            s.close()

    def run(self):
        while True:
            for key, _ in self.sel.select():
                key.data(key.fileobj)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--listen", required=True)
    Adapter(ap.parse_args().listen).run()
