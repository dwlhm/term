"""Real run of term.transport with the reference adapter (unix_adapter.py):

    python3 -I scripts/transport/transport_test.py [path/to/term]

In a session core of its own: a transport program lets parties in through
the adapter; each speaks the session link on its own connection, held by
the core to its grant. Checks what an observer and a controller may do, a
refused party, `termd grant ls`, kill -9 of the adapter (it is started
again; its parties were dropped, new ones get in), and ^C of the program
(the adapter and its channels go; the core and its sessions stay).
"""
import os
import signal
import struct
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # -I does not add it
from harness import FORBIDDEN, Core, adapter_pids, ask, check, party, spawn_body, sw, verdict, wait_for  # noqa: E402


def main(term):
    core = Core(term, "tpt-")
    try:
        local = core.session("/bin/sleep", "300")
        core.serve()
        scenario(core, local)
        crash_loop(core.ctl_bin, core.env, core.work)
    finally:
        core.close()
    verdict()


def scenario(core, local):
    net, prog = core.net, core.prog
    alice, why = party(net, b"alice")
    check("alice is let in", alice is not None, why)
    kind, p = ask(alice, sw.LIST)
    check("alice lists the local session", kind == sw.SESSIONS and struct.unpack_from("<I", p)[0] == 1, (kind, p[:8]))
    check("alice reads it", ask(alice, sw.READ, struct.pack("<II?", local, 0, False))[0] == sw.TEXT)
    check("alice (observe) may not send", ask(alice, sw.SEND, struct.pack("<I", local) + b"x") == ("fail", FORBIDDEN))
    check("alice may not create", ask(alice, sw.CREATE, spawn_body(["/bin/true"])) == ("fail", FORBIDDEN))
    bob, why = party(net, b"bob")
    check("bob is let in", bob is not None, why)
    kind, p = ask(bob, sw.CREATE, spawn_body(["/bin/sleep", "300"]))
    own = struct.unpack_from("<I", p)[0] if kind == sw.ATTACHED else 0
    check("bob (control, create) creates a session", own > 0, (kind, p[:8]))
    check("bob may not kill the local session", ask(bob, sw.KILL, struct.pack("<I", local)) == ("fail", FORBIDDEN))
    check("bob kills his own", own > 0 and ask(bob, sw.KILL, struct.pack("<I", own))[0] == sw.OK)
    _, why = party(net, b"mallory")
    check("mallory is refused with the reason", why == "refused: unknown party", why)
    _, why = party(net, b"boom")
    check("a failing principal hook refuses", why is not None and "no key for boom" in why, why)
    ls = core.daemon("grant", "ls").stdout
    check("termd grant ls shows the principals", "test:alice" in ls and "test:bob" in ls, ls)
    first = adapter_pids(net)
    check("one adapter runs", len(first) == 1, first)
    os.kill(first[0], signal.SIGKILL)
    try:
        ask(alice, sw.LIST)
        check("alice's channel went with the adapter", False)
    except (EOFError, RuntimeError, OSError):
        check("alice's channel went with the adapter", True)
    again = wait_for(lambda: [p for p in adapter_pids(net) if p not in first])
    check("the adapter is started again", len(again) == 1, again)
    carol, why = party(net, b"carol")
    check("a new party gets in after the restart", carol is not None and ask(carol, sw.LIST)[0] == sw.SESSIONS, why)
    prog.send_signal(signal.SIGINT)
    try:
        code = prog.wait(10)
    except subprocess.TimeoutExpired:
        code = None
    check("^C ends the program as cancelled (5)", code == 5, code)
    check("its adapter is gone", wait_for(lambda: not adapter_pids(net)), adapter_pids(net))
    try:
        ask(carol, sw.LIST)
        check("carol's channel is gone", False)
    except (EOFError, RuntimeError, OSError):
        check("carol's channel is gone", True)
    check("the core and the local session stay", str(local) in core.ctl("ls").stdout)


CRASHING = """local transport = require "term.transport"
return term.program { name = "crash", main = function(p)
  transport.serve(p, { run = { "term-adapter-that-is-not-there" }, backoff = { min = 0.1, max = 0.4 },
    principal = function() end, grant = function() end })
end }
"""


def crash_loop(ctl, env, work):
    """An adapter that cannot start is started again, waiting longer each time up to backoff.max."""
    with open(work + "/crash.lua", "w") as f:
        f.write(CRASHING)
    prog = subprocess.Popen([ctl, "run", work + "/crash.lua"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    time.sleep(1.6)
    prog.send_signal(signal.SIGINT)
    err = prog.communicate(timeout=10)[1]
    delays = [line.rsplit(" ", 1)[1] for line in err.splitlines() if "starting it again" in line]
    check("a crash loop backs off (0.1, 0.2, 0.4, then 0.4)", delays[:4] == ["0.1s", "0.2s", "0.4s", "0.4s"], err)
    check("it says how the adapter ended (exit 127: not found)", "exited with 127" in err, err)
    check("^C stops it as cancelled", prog.returncode == 5, prog.returncode)


if __name__ == "__main__":
    main(os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "term")
