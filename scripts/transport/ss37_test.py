"""SS37, real run: an adapter that crashes (kill -9) while it serves a party
touches nothing but its own channels.

    python3 -I scripts/transport/ss37_test.py [path/to/term]

Session A runs an app that keeps printing; session C idles; a local viewer
watches A. alice comes in through the adapter and follows A by state sync
(frames in flight). The adapter is killed -9, five times in a row, each time
while alice is attached: the core, its sessions and their programs, and the
local viewer go on as if nothing happened; alice's channel is gone (the core
drops her client); the adapter is started again, and alice gets back in and
attaches with a new epoch (a full frame from nothing).
"""
import os
import signal
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # -I does not add it
from harness import Core, adapter_pids, check, party, sw, verdict, wait_for  # noqa: E402

TICKER = "i=0; while :; do i=$((i+1)); echo tick $i; sleep 0.002; done"
CRASHES = 5


def first_frame(link, channel, timeout=5):
    """(base_seq, epoch) of the first frame on channel, None if none came."""
    end, data = time.time() + timeout, b""
    while time.time() < end:
        f = link.next(0.2)
        if f is None or f[1] != channel or f[0] != sw.DATA:
            continue
        link.send(sw.CREDIT, channel, struct.pack("<I", len(f[2])))
        data += f[2]
        if len(data) >= 4 + 5 + 20 and data[4] == 1:  # u32 message length, then REC_BEGIN
            _, base, epoch = struct.unpack_from("<QQI", data, 9)
            return base, epoch
    return None


def ticks(core, sid):
    """The last tick number session sid shows."""
    lines = [l for l in core.run("session", "read", str(sid)).stdout.split("\n") if l.startswith("tick ")]
    return int(lines[-1].split()[1]) if lines else 0


def rows(core):
    """id → (state, pid) of every session."""
    out = {}
    for row in core.run("session", "ls").stdout.split("\n")[1:]:
        cols = row.split()
        if cols:
            out[cols[0]] = (cols[1], cols[2])
    return out


def crash_once(core, a, viewer, stream, n):
    alice, why = party(core.net, b"alice")
    if not check("crash %d: alice is let in" % n, alice is not None, why):
        return
    channel = alice.attach(a, caps=sw.CAPS_TYPIST)
    got = first_frame(alice, channel)
    check("crash %d: alice's attach starts from nothing (base 0, an epoch)" % n, got is not None and got[0] == 0 and got[1] >= 1, got)
    before, seen = ticks(core, a), stream.bytes
    pid = adapter_pids(core.net)
    os.kill(pid[0], signal.SIGKILL)
    try:
        while True:
            if alice.next(2) is None:
                raise RuntimeError("still open")
    except (EOFError, OSError):
        check("crash %d: alice's channel is gone" % n, True)
    except RuntimeError as e:
        check("crash %d: alice's channel is gone" % n, False, e)
    check("crash %d: the core drops alice's client" % n, wait_for(lambda: "test:alice" not in core.run("client", "ls").stdout, 3))
    sw.pump(viewer, [stream], 0.5)
    check("crash %d: the local viewer still gets A's output" % n, stream.bytes > seen and not stream.closed, (seen, stream.bytes))
    check("crash %d: A's program goes on" % n, wait_for(lambda: ticks(core, a) > before, 3), (before, ticks(core, a)))
    check("crash %d: the adapter is started again" % n, wait_for(lambda: [p for p in adapter_pids(core.net) if p not in pid], 5))


def main(term):
    core = Core(term, "ts37-")
    try:
        a = core.session("/bin/sh", "-c", TICKER)
        c = core.session("/bin/sleep", "300")
        core.serve()
        viewer = sw.Link(core.work + "/s/core.sock")
        stream = sw.Stream(viewer.attach(a))
        sw.pump(viewer, [stream], 0.5)
        start = rows(core)
        for n in range(1, CRASHES + 1):
            crash_once(core, a, viewer, stream, n)
        end = rows(core)
        check("the sessions and their programs are the same (ids, pids, states)", start == end, (start, end))
        check("session C was never touched", end.get(str(c), ("",))[0] != "exited", end)
        check("the transport program still runs", core.prog.poll() is None, core.prog.poll())
        carol, why = party(core.net, b"carol")
        check("a party gets in after the last crash", carol is not None, why)
    finally:
        core.close()
    verdict()


if __name__ == "__main__":
    main(os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "term")
