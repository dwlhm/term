"""Real run of `termctl guest <g>` (W4-6c): a Remote guest gets exactly the
rights its grant file names.

    python3 -I scripts/transport/guest_bridge_test.py [path/to/term]

The grant file is written straight into a sandbox config dir (no OS auth). The
bridge's stdin/stdout is a socketpair, the way sshd gives it to a forced
command. Checks that the guest's text reaches its granted session, that
another session is refused, and that a `never` (local_only) grant gives it
nothing.
"""
import os
import socket
import struct
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # -I does not add it
from harness import FORBIDDEN, Core, ask, check, sw, verdict, wait_for  # noqa: E402

GRANT = 'return term.contract {\n  allow = {\n    observe = {sessions = {%d}, expiry = "%s"},\n    act = {sessions = {%d}, expiry = "%s"},\n  },\n}\n'


def bridge(core, name):
    """(process, link, preamble); link is None when the bridge refused."""
    ours, theirs = socket.socketpair()
    proc = subprocess.Popen([core.ctl_bin, "guest", name], stdin=theirs, stdout=theirs, stderr=subprocess.PIPE, env=core.env, text=True)
    theirs.close()
    ours.settimeout(5)
    line = b""
    try:
        while not line.endswith(b"\n"):
            b = ours.recv(1)
            if not b:
                break
            line += b
    except socket.timeout:
        pass
    if not line.endswith(b"\n"):
        ours.close()
        proc.kill()
        return proc, None, line.decode(errors="replace") + proc.communicate()[1]
    return proc, sw.Link.over(ours.detach()), line.decode().strip()


def write_grant(core, name, expiry, s1):
    d = os.path.join(core.env["XDG_CONFIG_HOME"], "term", "grants")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, name + ".lua"), "w") as f:
        f.write(GRANT % (s1, expiry, s1, expiry))


def scenario(core):
    script = "read x; echo GOT_$x; sleep 300"
    s1, s2 = core.session("/bin/sh", "-c", script), core.session("/bin/sh", "-c", script)
    write_grant(core, "open", "1h", s1)
    write_grant(core, "never", "never", s1)

    proc, link, pre = bridge(core, "open")
    check("the bridge lets the guest in (%s)" % pre, link is not None, pre)
    check("the guest reads its session", ask(link, sw.READ, struct.pack("<II", s1, 0))[0] == sw.TEXT)
    check("the guest sends to its session", ask(link, sw.SEND, struct.pack("<I", s1) + b"hi\n")[0] == sw.OK)
    check("and the text reached the session", wait_for(lambda: "GOT_hi" in core.ctl("read", str(s1)).stdout, 5), core.ctl("read", str(s1)).stdout)
    check("another session is refused", ask(link, sw.SEND, struct.pack("<I", s2) + b"no\n") == ("fail", FORBIDDEN))
    check("and untouched", "GOT_no" not in core.ctl("read", str(s2)).stdout)
    link.close()
    proc.wait(5)

    proc, link, pre = bridge(core, "never")
    check("a `never` grant is accepted", link is not None, pre)
    check("but gives a Remote nothing to read", ask(link, sw.READ, struct.pack("<II", s1, 0)) == ("fail", FORBIDDEN))
    check("or to send", ask(link, sw.SEND, struct.pack("<I", s1) + b"x\n") == ("fail", FORBIDDEN))
    link.close()
    proc.wait(5)


def main(term):
    core = Core(term, "w46c-")
    for key, sub in (("XDG_CONFIG_HOME", "cfg"), ("TMPDIR", "tmp")):
        core.env[key] = os.path.join(core.work, sub)
    os.makedirs(core.env["TMPDIR"], exist_ok=True)
    try:
        scenario(core)
    finally:
        core.close()
    verdict()


if __name__ == "__main__":
    main(os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "term")
