"""Real run of `termd bridge-stream <nama>`, one inbound stream of a linked peer
(spec doc tab "termbridge riset": laws R2 and R3, decisions 5, 11, 17):

    python3 -I scripts/transport/bridge_stream_test.py [path/to/bin/termd]

The stream is a socketpair given to the command as stdin and stdout, the way
termbridge gives it one. The far end speaks a whole session link, HELLO
first. Checks:
  R2  without a usable grant (none, broken, expired) every request is
      Forbidden and LIST shows nothing, while local clients keep everything;
  R3  with a grant the stream gets exactly it, as principal <nama>, Remote,
      and the audit trail names that principal on its narrow and its denials;
  the HELLO answers the core would give (version, role, not a HELLO, none
  in time), a core started when none runs, and the end of the stream
  ending the command and its client;
  D6  past core.CORE_MAX_REMOTE Remote streams the next one hears Busy.
Exit 0 when every check passes.
"""
import json
import os
import socket
import struct
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # -I does not add it
import harness  # noqa: E402
from harness import FORBIDDEN, Core, ask, check, spawn_body, sw, verdict, wait_for  # noqa: E402

ROLE_CORE, ROLE_CLI = 1, 4
FAIL_BAD_REQUEST, FAIL_BUSY, FAIL_VERSION = 3, 5, 6
REMOTE_MAX = 8  # core.CORE_MAX_REMOTE
EXIT_ERROR, EXIT_REJECTED = 1, 5
HELLO_WAIT_S = 2  # ipc.SERVER_HELLO_MS
GRANT = 'return term.define {\n  allow = {\n    observe = {sessions = {%d}, expiry = "1h"},\n  },\n}\n'


def stream(core, name):
    """(process, our end of the stream)."""
    ours, theirs = socket.socketpair()
    proc = subprocess.Popen([core.termd_bin, "bridge-stream", name], stdin=theirs, stdout=theirs, stderr=subprocess.PIPE, env=core.env, text=True)
    theirs.close()
    ours.settimeout(5)
    return proc, ours


def frame(sock):
    """(kind, payload) of the next frame, None at EOF."""
    head = b""
    while len(head) < 9:
        b = sock.recv(9 - len(head))
        if not b:
            return None
        head += b
    kind, _, n = struct.unpack("<BII", head)
    body = b""
    while len(body) < n:
        b = sock.recv(n - len(body))
        if not b:
            return None
        body += b
    return kind, body


def hello(sock, version=sw.PROTO_VERSION, role=ROLE_CLI):
    sock.sendall(struct.pack("<BII", sw.HELLO, 0, 4 + 1 + 8 + 4 + 4) + struct.pack("<IBQ", version, role, 0) + sw._str(b"test"))
    return frame(sock)


def linked(core, name, role=ROLE_CLI):
    """(process, link) past an accepted HELLO, or (process, None)."""
    proc, sock = stream(core, name)
    first = hello(sock, role=role)
    if first is None or first[0] != sw.HELLO:
        return proc, None
    return proc, sw.Link.over(sock.detach())


def write_grant(core, name, text):
    d = os.path.join(core.env["XDG_CONFIG_HOME"], "term", "grants")
    os.makedirs(d, mode=0o700, exist_ok=True)
    os.chmod(d, 0o700)
    path = os.path.join(d, name + ".lua")
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, 0o600)


def audit(core):
    """The audit trail, read the way the owner reads it (termctl grant log)."""
    out = core.ctl("grant", "log", "--json").stdout
    return [json.loads(line) for line in out.splitlines() if line.strip()]


def remote_clients(core, principal):
    """Connected clients acting as principal, Remote (termctl grant ls)."""
    out = core.ctl("grant", "ls", "--json").stdout
    rows = json.loads(out).get("clients") or [] if out.strip() else []
    return [r for r in rows if r.get("principal") == principal and r.get("remote")]


def end(proc, link):
    link.close()
    return wait_for(lambda: proc.poll() is not None, 3) and proc.returncode == 0


def r2(core, s1):
    expired = 'return term.define {\n  expires_at = 1,\n  allow = {\n    observe = {sessions = {%d}, expiry = "1h"},\n  },\n}\n' % s1
    write_grant(core, "broken", "return term.define {")
    write_grant(core, "expired", expired)
    for name, why in (("nobody", "no grant"), ("broken", "broken grant"), ("expired", "expired grant")):
        proc, link = linked(core, name)
        if not check("R2 %s: the HELLO is answered" % why, link is not None):
            continue
        kind, p = ask(link, sw.LIST)
        check("R2 %s: LIST shows no session" % why, kind == sw.SESSIONS and struct.unpack_from("<I", p)[0] == 0, (kind, p[:4]))
        check("R2 %s: READ is Forbidden" % why, ask(link, sw.READ, struct.pack("<II", s1, 0)) == ("fail", FORBIDDEN))
        check("R2 %s: SEND is Forbidden" % why, ask(link, sw.SEND, struct.pack("<I", s1) + b"x") == ("fail", FORBIDDEN))
        check("R2 %s: CREATE is Forbidden" % why, ask(link, sw.CREATE, spawn_body(["/bin/true"])) == ("fail", FORBIDDEN))
        ls = core.ctl("ls")
        check("R2 %s: a local client still lists the session" % why, ls.returncode == 0 and str(s1) in ls.stdout, (ls.returncode, ls.stdout, ls.stderr))
        check("R2 %s: the stream ends cleanly" % why, end(proc, link), proc.poll())
        check("R2 %s: and says why on stderr" % why, "every request is Forbidden" in proc.stderr.read())


def r3(core, s1, s2):
    write_grant(core, "peer", GRANT % s1)
    proc, link = linked(core, "peer")
    if not check("R3: the HELLO is answered", link is not None):
        return
    check("R3: the granted session reads", ask(link, sw.READ, struct.pack("<II", s1, 0))[0] == sw.TEXT)
    check("R3: another session is Forbidden", ask(link, sw.READ, struct.pack("<II", s2, 0)) == ("fail", FORBIDDEN))
    check("R3: observe gives no SEND", ask(link, sw.SEND, struct.pack("<I", s1) + b"x") == ("fail", FORBIDDEN))
    ls = core.ctl("grant", "ls", "--json")
    check("R3: termctl grant ls shows a Remote client acting as peer", len(remote_clients(core, "peer")) == 1,
          (ls.returncode, ls.stdout[-400:], ls.stderr[-400:]))
    rows = audit(core)
    check("R3: the narrow is audited as peer, Remote", any(r.get("event") == "narrow" and r.get("principal") == "peer" and r.get("remote") for r in rows), rows[-3:])
    check("R3: the denials name the principal", any(r.get("event") == "deny" and r.get("principal") == "peer" for r in rows), rows[-3:])
    check("R3: closing the stream ends the command", end(proc, link), proc.poll())
    check("R3: and its client", wait_for(lambda: not remote_clients(core, "peer"), 3), remote_clients(core, "peer"))


def handshake(core):
    v = sw.PROTO_VERSION
    other = ((v >> 16) << 16) | ((((v >> 8) & 255) + 1) << 8)
    proc, sock = stream(core, "peer")
    first, second = hello(sock, version=other), frame(sock)
    check("another minor version gets HELLO", first is not None and first[0] == sw.HELLO, first)
    check("then FAIL Version", second is not None and second[0] == sw.FAIL and second[1][4] == FAIL_VERSION, second)
    check("and exit 5", wait_for(lambda: proc.poll() is not None, 3) and proc.returncode == EXIT_REJECTED, proc.poll())
    sock.close()

    proc, sock = stream(core, "peer")
    first, second = hello(sock, role=ROLE_CORE), frame(sock)
    check("a role that may not connect gets FAIL Bad_Request", second is not None and second[0] == sw.FAIL and second[1][4] == FAIL_BAD_REQUEST, (first, second))
    sock.close()
    proc.wait(3)

    proc, sock = stream(core, "peer")
    sock.sendall(struct.pack("<BII", sw.LIST, 0, 4) + struct.pack("<I", 1))
    check("a first frame that is not HELLO is closed", frame(sock) is None)
    check("with exit 1", wait_for(lambda: proc.poll() is not None, 3) and proc.returncode == EXIT_ERROR, proc.poll())
    sock.close()

    proc, sock = stream(core, "peer")
    started = time.time()
    check("no HELLO in time ends the command", wait_for(lambda: proc.poll() is not None, HELLO_WAIT_S + 3) and proc.returncode == EXIT_ERROR, proc.poll())
    check("after the HELLO wait", time.time() - started >= HELLO_WAIT_S - 0.2, time.time() - started)
    sock.close()

    proc, link = linked(core, "peer", role=sw.ROLE_VIEWER)
    check("a viewer's HELLO is answered too", link is not None)
    if link is not None:
        check("and it links as a client", ask(link, sw.READ, struct.pack("<II", 1, 0))[0] in (sw.TEXT, "fail"))
        end(proc, link)


def remote_cap(core):
    """D6 through the helper: past REMOTE_MAX Remote streams the next hears Busy."""
    held = [linked(core, "peer") for _ in range(REMOTE_MAX)]
    check("D6: %d streams are let in" % REMOTE_MAX, all(link is not None for _, link in held))
    proc, sock = stream(core, "peer")
    first, second = hello(sock), frame(sock)
    check("D6: the next stream gets HELLO", first is not None and first[0] == sw.HELLO, first)
    check("D6: then FAIL Busy", second is not None and second[0] == sw.FAIL and second[1][4] == FAIL_BUSY, second)
    check("D6: and exit 5", wait_for(lambda: proc.poll() is not None, 3) and proc.returncode == EXIT_REJECTED, proc.poll())
    sock.close()
    ls = core.ctl("ls")
    check("D6: a local client still lists", ls.returncode == 0, (ls.returncode, ls.stdout, ls.stderr))
    p0, l0 = held.pop()
    end(p0, l0)
    proc, link = linked(core, "peer")
    check("D6: a freed slot is taken again", link is not None)
    if link is not None:
        end(proc, link)
    for p, link in held:
        end(p, link)


def fresh_core(term):
    core = Core(term, "brs0-")
    for key, sub in (("XDG_CONFIG_HOME", "cfg"), ("TMPDIR", "tmp")):
        core.env[key] = os.path.join(core.work, sub)
    os.makedirs(core.env["TMPDIR"], exist_ok=True)
    return core


def main(termd):
    core = fresh_core(termd)
    try:
        proc, link = linked(core, "nobody")
        check("a stream starts the core when none runs", link is not None and "running" in core.ctl("status").stdout.lower(), core.ctl("status").stdout)
        if link is not None:
            end(proc, link)
        script = "read x; echo GOT_$x; sleep 300"
        s1, s2 = core.session("/bin/sh", "-c", script), core.session("/bin/sh", "-c", script)
        r2(core, s1)
        r3(core, s1, s2)
        handshake(core)
        remote_cap(core)
    finally:
        core.close()
    verdict()


if __name__ == "__main__":
    main(os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "bin/termd")
    sys.exit(1 if harness.fails else 0)
