"""Real run of `term transport stdio` (a session link over a byte pipe):

    python3 -I scripts/transport/stdio_test.py [path/to/term]

The pipe is a socketpair given to the command as stdin and stdout, the way
sshd gives it a forced command's. Checks the preamble, that the grant and
principal on the command line hold (observe, control with create, a session
scope), that pixels never come as fds over a pipe, refused flags and
principals, and that closing the pipe ends the command and its client.
"""
import os
import socket
import struct
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # -I does not add it
from harness import FORBIDDEN, Core, ask, check, spawn_body, sw, verdict, wait_for  # noqa: E402

CAP_IMAGES, CAP_IMAGE_SHM = 1 << 2, 1 << 6


def stdio(core, *flags):
    """(process, link, preamble); link is None when the command refused."""
    ours, theirs = socket.socketpair()
    proc = subprocess.Popen([core.term, "transport", "stdio", *flags], stdin=theirs, stdout=theirs, stderr=subprocess.PIPE, env=core.env, text=True)
    theirs.close()
    line = b""
    ours.settimeout(5)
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
        return proc, None, line.decode(errors="replace")
    return proc, sw.Link.over(ours.detach()), line.decode().strip()


def scenario(core, local):
    v = sw.PROTO_VERSION
    proc, link, pre = stdio(core, "--principal", "ssh:alice")
    check("the preamble names version and mode", pre == "term-stdio 1 %d.%d.%d observe" % (v >> 16, v >> 8 & 255, v & 255), pre)
    kind, p = ask(link, sw.LIST)
    check("an observer lists the sessions", kind == sw.SESSIONS and struct.unpack_from("<I", p)[0] == 1, (kind, p[:8]))
    check("an observer may not send", ask(link, sw.SEND, struct.pack("<I", local) + b"x") == ("fail", FORBIDDEN))
    check("an observer may not create", ask(link, sw.CREATE, spawn_body(["/bin/true"])) == ("fail", FORBIDDEN))
    check("termd grant ls shows the principal", "ssh:alice" in core.daemon("grant", "ls").stdout)
    link.close()
    check("closing the pipe ends the command", wait_for(lambda: proc.poll() is not None, 3) and proc.returncode == 0, proc.poll())
    check("and its client", wait_for(lambda: "ssh:alice" not in core.daemon("grant", "ls").stdout, 3))

    proc, link, pre = stdio(core, "--principal", "ssh:bob", "--mode", "control", "--create")
    check("control is in the preamble", pre.endswith(" control"), pre)
    kind, p = ask(link, sw.CREATE, spawn_body(["/bin/sleep", "300"]))
    own = struct.unpack_from("<I", p)[0] if kind == sw.ATTACHED else 0
    check("control with create creates a session", own > 0, (kind, p[:8]))
    check("but may not kill the local one", ask(link, sw.KILL, struct.pack("<I", local)) == ("fail", FORBIDDEN))
    check("and kills its own", own > 0 and ask(link, sw.KILL, struct.pack("<I", own))[0] == sw.OK)
    caps = sw.CAP_STATE_SYNC | sw.CAP_SEMANTIC_INPUT | CAP_IMAGES | CAP_IMAGE_SHM
    body = struct.pack("<I", local) + sw._size(80, 24) + struct.pack("<BQQQI", False, caps, 0, 0, sw.MODEL_VERSION)
    kind, p = ask(link, sw.ATTACH, body)
    granted = struct.unpack_from("<Q", p, 8)[0] if kind == sw.ATTACHED else 0
    check("pixels never come as fds over a pipe (no IMAGE_SHM), images still do", kind == sw.ATTACHED and not granted & CAP_IMAGE_SHM and granted & CAP_IMAGES, (kind, hex(granted)))
    link.close()
    proc.wait(5)

    other = core.session("/bin/sleep", "300")
    proc, link, _ = stdio(core, "--principal", "ssh:carol", "--session", str(other))
    kind, p = ask(link, sw.LIST)
    ids = [struct.unpack_from("<I", p, 4)[0]] if kind == sw.SESSIONS and struct.unpack_from("<I", p)[0] == 1 else p[:8]
    check("--session scopes what it sees", ids == [other], ids)
    link.close()
    proc.wait(5)

    for flags, why in ((["--principal", "local"], "the local principal"), (["--mode", "observe"], "no principal"), (["--principal", "x", "--mode", "admin"], "a bad mode"), (["--principal", "x", "--session", "0"], "a bad session")):
        proc, link, _ = stdio(core, *flags)
        err = proc.communicate(timeout=5)[1]
        check("refused: %s (exit %s)" % (why, proc.returncode), link is None and proc.returncode != 0 and err.strip() != "", err)


def main(term):
    core = Core(term, "tst-")
    try:
        scenario(core, core.session("/bin/sleep", "300"))
    finally:
        core.close()
    verdict()


if __name__ == "__main__":
    main(os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "term")
