"""The adapter's side of term.transport's control channel (docs/PROTOCOL.md,
"Transports"): fd 3, frames [kind u8][channel u32 LE][len u32 LE][payload]
on channel 0; a frame with an fd is kind 255 whose payload is [kind u8] +
body, and the fd comes with it (SCM_RIGHTS; the n-th such frame owns the
n-th fd received).
"""
import collections
import socket
import struct

HDR = struct.Struct("<BII")
HELLO, OPEN, CHANNEL, REFUSE, WITH_FD = 16, 17, 18, 19, 255


def _str(b):
    return struct.pack("<I", len(b)) + b


class Control:
    def __init__(self, fd=3):
        self.s = socket.socket(fileno=fd)
        self.buf = bytearray()
        self.fds = collections.deque()
        self.hello = None  # (control version, session link version) once read

    def fileno(self):
        return self.s.fileno()

    def open(self, *parties):
        """Asks term to let each (pid, claim bytes) party in (one write)."""
        out = b""
        for pid, claim in parties:
            body = struct.pack("<I", pid) + _str(claim)
            out += HDR.pack(OPEN, 0, len(body)) + body
        self.s.sendall(out)

    def read(self):
        """Reads what came; False once term closed the channel."""
        data, fds, _, _ = socket.recv_fds(self.s, 1 << 16, 8)
        self.fds.extend(fds)
        self.buf += data
        return bool(data)

    def answers(self):
        """The answers read so far: ("channel", id, control, create, fd) or
        ("refuse", id, reason); HELLO is kept in self.hello."""
        out = []
        while len(self.buf) >= HDR.size:
            kind, _, n = HDR.unpack_from(self.buf)
            if len(self.buf) < HDR.size + n:
                break
            p = bytes(self.buf[HDR.size:HDR.size + n])
            del self.buf[:HDR.size + n]
            if kind == WITH_FD:
                fd = self.fds.popleft()
                if p[0] == CHANNEL:
                    pid, control, create = struct.unpack_from("<I??", p, 1)
                    out.append(("channel", pid, control, create, fd))
            elif kind == HELLO:
                self.hello = struct.unpack_from("<II", p)
            elif kind == REFUSE:
                pid, n = struct.unpack_from("<II", p)
                out.append(("refuse", pid, p[8:8 + n].decode(errors="replace")))
        return out
