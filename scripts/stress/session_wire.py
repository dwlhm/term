"""Minimal client of the core's session link (docs/PROTOCOL.md).

Frame: [kind u8][channel u32 LE][len u32 LE][payload]. Every channel 0 frame
after HELLO starts with u32 req (0 = a notice). Only what the stress check
needs: HELLO, CREATE, ATTACH as a read-only raw stream (Q4) of DATA with
CREDIT, and typing as a raw input event on a state-sync attach.
"""
import collections
import socket
import struct
import time

HDR = struct.Struct("<BII")
DATA, CREDIT, CLOSE = 0, 1, 2
HELLO, LIST, CREATE, KILL, ATTACH = 10, 60, 61, 62, 63
READ, SEND, SESSIONS, OK, TEXT = 66, 67, 80, 85, 87
BLOCK_SUB = 78
V_EVENT = 112  # one semantic input (state_sync/wire)
IN_RAW = 7
ATTACHED, FAIL = 82, 84
CAP_STATE_SYNC, CAP_SEMANTIC_INPUT, CAP_RAW_STREAM = 1 << 0, 1 << 1, 1 << 5
CAPS_TYPIST = CAP_STATE_SYNC | CAP_SEMANTIC_INPUT  # frames it never reads, input it sends
ROLE_VIEWER = 3
PROTO_VERSION = 0x000B00  # session link 0.11.0 (major<<16 | minor<<8 | patch)
MODEL_VERSION = 0x000300  # state_sync model 0.3.0: a state-sync attach must name it


def _str(b):
    return struct.pack("<I", len(b)) + b


def _size(cols, rows):
    return struct.pack("<HHHH", cols, rows, cols * 10, rows * 20)


class Link:
    @classmethod
    def over(cls, fd):
        """A link on a socket already past HELLO (one term.transport hands an adapter)."""
        link = cls.__new__(cls)
        link.s = __import__("socket").socket(fileno=fd)
        link.s.setblocking(True)
        link.buf, link.held, link.req = bytearray(), collections.deque(), 0
        return link

    def __init__(self, sock_path, timeout=5.0):
        deadline = time.time() + timeout
        while True:
            self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                self.s.connect(sock_path)
                break
            except OSError:
                self.s.close()
                if time.time() > deadline:
                    raise
                time.sleep(0.05)
        self.buf = bytearray()
        self.held = collections.deque()  # frames that arrived while waiting for an answer
        self.req = 0
        self.send(HELLO, 0, struct.pack("<IBQ", PROTO_VERSION, ROLE_VIEWER, 0) + _str(b"stress"))
        f = self.next(5)
        if f is None or f[0] != HELLO:
            raise RuntimeError("no HELLO from the core")

    def close(self):
        self.s.close()

    def send(self, kind, channel, payload=b""):
        self.s.sendall(HDR.pack(kind, channel, len(payload)) + payload)

    def next(self, timeout=None):
        """The next frame, None on timeout; EOFError when the core is gone."""
        return self.held.popleft() if self.held else self._recv_frame(timeout)

    def _recv_frame(self, timeout):
        """The next frame off the socket (not the held ones)."""
        self.s.settimeout(timeout)
        while True:
            if len(self.buf) >= HDR.size:
                kind, channel, n = HDR.unpack_from(self.buf)
                if len(self.buf) >= HDR.size + n:
                    payload = bytes(self.buf[HDR.size:HDR.size + n])
                    del self.buf[:HDR.size + n]
                    return kind, channel, payload
            try:
                chunk = self.s.recv(1 << 20)
            except socket.timeout:
                return None
            except OSError:
                chunk = b""
            if not chunk:
                raise EOFError("core closed the link")
            self.buf += chunk

    def _attached(self, req):
        """Waits for the answer to `req`; other frames stay queued for next()."""
        early = []
        try:
            while True:
                f = self._recv_frame(5)
                if f is None:
                    raise RuntimeError("no answer to CREATE/ATTACH")
                kind, _, p = f
                if kind == FAIL and struct.unpack_from("<I", p)[0] == req:
                    raise RuntimeError("core refused: %r" % p[5:])
                if kind == ATTACHED and struct.unpack_from("<I", p)[0] == req:
                    _, sid, channel = struct.unpack_from("<III", p)
                    return sid, channel
                early.append(f)
        finally:
            self.held.extend(early)

    def answer(self, req, timeout=5):
        """The answer (kind, channel, payload) to req; other frames stay queued."""
        early = []
        try:
            while True:
                f = self._recv_frame(timeout)
                if f is None:
                    raise RuntimeError("no answer to request %d" % req)
                if f[1] == 0 and len(f[2]) >= 4 and struct.unpack_from("<I", f[2])[0] == req:
                    return f
                early.append(f)
        finally:
            self.held.extend(early)

    def request(self, kind, body):
        """Sends one channel 0 request; its req."""
        self.req += 1
        self.send(kind, 0, struct.pack("<I", self.req) + body)
        return self.req

    def create(self, argv, cols=80, rows=24, caps=CAP_RAW_STREAM):
        spec = _str(b"") + struct.pack("<I", len(argv)) + b"".join(_str(a.encode()) for a in argv)
        spec += struct.pack("<I", 0) + _str(b"/tmp") + _size(cols, rows) + struct.pack("<QQQI", caps, 0, 0, MODEL_VERSION)
        return self._attached(self.request(CREATE, spec))

    def attach(self, sid, cols=80, rows=24, caps=CAP_RAW_STREAM, observe=False):
        body = struct.pack("<I", sid) + _size(cols, rows) + struct.pack("<BQQQI", observe, caps, 0, 0, MODEL_VERSION)
        return self._attached(self.request(ATTACH, body))[1]

    def type_raw(self, channel, data):
        """Types bytes on a state-sync attach: an IN_RAW record in V_EVENT."""
        body = struct.pack("<I", len(data)) + data
        self.send(V_EVENT, channel, struct.pack("<BI", IN_RAW, len(body)) + body)

    def block_sub(self, sid, enable=True):
        body = struct.pack("<I?", sid, enable)
        req = self.request(BLOCK_SUB, body)
        return self.answer(req)


class Stream:
    """Counts what one attach channel delivered and grants credit for it."""

    def __init__(self, channel, marker=b""):
        self.channel, self.marker = channel, marker
        self.bytes = 0
        self.done = self.closed = False
        self._tail = b""

    def feed(self, link, kind, channel, payload):
        if channel != self.channel:
            return False
        if kind == CLOSE:
            self.closed = True
        if kind != DATA:
            return True
        self.bytes += len(payload)
        seen = self._tail + payload
        if self.marker and self.marker in seen:
            self.done = True
        self._tail = seen[-32:]
        link.send(CREDIT, channel, struct.pack("<I", len(payload)))
        return True


def pump(link, streams, seconds, until_done=False):
    """Serve every stream for `seconds` (or until each is done or closed)."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        if until_done and all(s.done or s.closed for s in streams):
            return all(s.done for s in streams)
        f = link.next(0.2)
        if f is not None:
            for s in streams:
                if s.feed(link, *f):
                    break
    return all(s.done for s in streams)
