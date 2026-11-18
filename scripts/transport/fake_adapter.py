"""Adapters that misbehave or check one thing, for the program tests
(src/features/session_core/tests/program_transport_test.odin).

    python3 fake_adapter.py MODE OUT

dup        OPEN 1 twice (term stops it)
flood      33 OPENs; exits 0 once all 33 are refused (the 33rd at once)
exit3      exits 3
group      starts `sleep 300` (its pid in OUT), sends OPEN 1, then waits
admit      OPEN 1; on its channel: LIST, writes the session count to OUT
"""
import os
import struct
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "..", "stress")]  # -I adds neither
from control import Control  # noqa: E402
import session_wire as sw  # noqa: E402


def answers(ctl, want, deadline=10):
    got, end = [], time.time() + deadline
    while len(got) < want and time.time() < end:
        if not ctl.read():
            break
        got += ctl.answers()
    return got


def main(mode, out):
    ctl = Control()
    if mode == "dup":
        ctl.open((1, b"x"), (1, b"x"))
        time.sleep(30)
    elif mode == "flood":
        ctl.open(*[(i, b"p%d" % i) for i in range(1, 34)])
        got = answers(ctl, 33)
        sys.exit(0 if len(got) == 33 and all(a[0] == "refuse" for a in got) else 9)
    elif mode == "exit3":
        sys.exit(3)
    elif mode == "group":
        child = subprocess.Popen(["sleep", "300"])
        with open(out, "w") as f:
            f.write(str(child.pid))
        ctl.open((1, b"x"))
        time.sleep(300)
    elif mode == "admit":
        ctl.open((1, b"x"))
        got = answers(ctl, 1)
        if not got or got[0][0] != "channel":
            sys.exit(8)
        link = sw.Link.over(got[0][4])
        req = link.request(sw.LIST, b"")
        kind, _, p = link.answer(req)
        with open(out, "w") as f:
            f.write("%d %d" % (kind, struct.unpack_from("<I", p, 4)[0] if kind == sw.SESSIONS else -1))
    sys.exit(0)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "/dev/null")
