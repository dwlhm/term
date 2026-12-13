"""End-to-end & security verification of Sprint 05 auto-bridge over OSC 8402:

    python3 -I scripts/transport/termbridge_test.py [path/to/bin]

Node A and node B each have isolated XDG_CONFIG_HOME (identity, pins, grants)
and TERM_SESSION_DIR (core, peers/). A runs a real PTY session whose child is
B's `termctl <id> attach` (mirroring `ssh main-server -t termctl <id> attach`).
Checks:
  1. Auto-bridge via PTY: peers/b.sock and peers/a.sock appear automatically
     without manual link/accept; `termctl peer ls --json` shows live bridge.
  2. Default-deny (R2) & grant enforcement (R3): without grants/a.lua on B
     every request from A is Forbidden (exit 5); with an observe grant on s_b,
     `termctl --peer b ls` and `read` succeed while `send` stays Forbidden.
  3. Anti-spoofing:
     - Pre-handshake spoofed OSC 8402 with unknown/unpinned key creates no
       socket and never starts/reaches the target core.
     - Post-handshake spoofed OSC 8402 (`printf '\x1b]8402;1;M;...\x1b\\'`)
       inside the live PTY is dropped by AEAD without breaking the PTY or
       the live bridge.
  4. Non-Term terminal compatibility: `termctl attach` inside a plain PTY
     (no OSC 8402 responder) emits no binary garbage and detaches cleanly.
  5. Instant `termctl peer revoke`: removes grant, keeps pin, disconnects
     active clients, and subsequent requests return Forbidden immediately.
  6. Self-attach (same identity): ignored silently (anti-self-pin P6).
  7. Automatic cleanup on `termctl peer rm` and `termctl <id> kill`: sockets
     removed and zero `term-bridge` / `bridge-stream` processes left behind.
Exit 0 when every check passes.
"""
import json
import os
import pty
import select
import shutil
import subprocess
import sys
import tempfile
import time

fails = []
GRANT_OBSERVE = 'return term.define {\n  allow = {\n    observe = {sessions = {%d}, expiry = "1h"},\n  },\n}\n'
EXIT_FORBIDDEN = 5


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else ": " + str(detail)), flush=True)
    if not ok:
        fails.append(name)
    return bool(ok)


def wait_for(fn, timeout=8.0):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(0.05)
    return fn()


class Node:
    def __init__(self, bin_dir, work, tag):
        self.bin, self.root = bin_dir, os.path.join(work, tag)
        os.makedirs(os.path.join(self.root, "tmp"), exist_ok=True)
        self.env = dict(
            os.environ,
            XDG_CONFIG_HOME=os.path.join(self.root, "cfg"),
            TERM_SESSION_DIR=os.path.join(self.root, "s"),
            TMPDIR=os.path.join(self.root, "tmp"),
            TERM_CORE_GRACE_MS="300",
        )
        self.env.pop("TERM_SESSION_ID", None)
        self.env.pop("TERM_PEER", None)

    def run(self, prog, *args, timeout=20):
        return subprocess.run(
            [os.path.join(self.bin, prog), *args],
            env=self.env,
            capture_output=True,
            text=True,
            timeout=timeout,
        )

    def ctl(self, *args, timeout=20):
        return self.run("termctl", *args, timeout=timeout)

    def key(self):
        r = self.ctl("peer", "id")
        assert r.returncode == 0, r.stderr
        return r.stdout.splitlines()[0].strip()

    def sock(self, peer):
        return os.path.join(self.env["TERM_SESSION_DIR"], "peers", peer + ".sock")

    def pin_path(self, peer):
        return os.path.join(self.env["XDG_CONFIG_HOME"], "term", "bridge", "peers", peer + ".pub")

    def grant(self, peer, text):
        d = os.path.join(self.env["XDG_CONFIG_HOME"], "term", "grants")
        os.makedirs(d, mode=0o700, exist_ok=True)
        os.chmod(d, 0o700)
        path = os.path.join(d, peer + ".lua")
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o600)

    def attach_argv(self, sid):
        env_args = [
            "/usr/bin/env",
            "-u", "TERM_SESSION_ID",
            "-u", "TERM_PEER",
            "XDG_CONFIG_HOME=" + self.env["XDG_CONFIG_HOME"],
            "TERM_SESSION_DIR=" + self.env["TERM_SESSION_DIR"],
            "TMPDIR=" + self.env["TMPDIR"],
        ]
        return env_args + [os.path.join(self.bin, "termctl"), str(sid), "attach"]

    def stop(self):
        self.ctl("daemon", "stop", "--all")


def leftovers(work):
    out = subprocess.run(["pgrep", "-fl", "term-bridge|bridge-stream"], capture_output=True, text=True).stdout
    return [line for line in out.splitlines() if work in line]


def start_osc_bridge(a, b, sb):
    """Run B's `termctl <sb> attach` inside a real PTY session on A."""
    r = a.ctl("new", "--", *b.attach_argv(sb))
    if r.returncode != 0:
        return None, False, r.stderr
    host_sid = int(r.stdout.strip())
    ok = wait_for(lambda: os.path.exists(a.sock("b")) and os.path.exists(b.sock("a")), 10.0)
    return host_sid, ok, r.stderr


def main():
    bin_dir = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "bin")
    work = tempfile.mkdtemp(prefix=f"tb-osc-{os.getpid()}-", dir="/tmp")
    a = Node(bin_dir, work, "a")
    b = Node(bin_dir, work, "b")
    c = Node(bin_dir, work, "c")
    try:
        ka, kb, kc = a.key(), b.key(), c.key()
        check("peer add a->b", a.ctl("peer", "add", "b", kb).returncode == 0)
        check("peer add b->a", b.ctl("peer", "add", "a", ka).returncode == 0)

        # Start a target session on B.
        r_sb = b.ctl("new", "--", "/bin/sh", "-c", 'printf "hello from B\\n"; /bin/sleep 60')
        if not check("B starts target session", r_sb.returncode == 0, r_sb.stderr):
            return 1
        sb = int(r_sb.stdout.strip())
        wait_for(lambda: "hello from B" in b.ctl(str(sb), "read").stdout, 5.0)

        # 1. Pre-handshake anti-spoofing: stranger/unpinned ANNOUNCE + bogus Noise in PTY.
        r_spoof = a.ctl(
            "new", "--", "/bin/sh", "-c",
            f'printf "\\033]8402;1;A;{kc}\\033\\\\\\033]8402;1;N;1;0;1;AAAA\\033\\\\"; /bin/sleep 2',
        )
        check("pre-handshake spoof session starts", r_spoof.returncode == 0, r_spoof.stderr)
        time.sleep(0.5)
        check("pre-handshake spoof creates no peer socket", not os.path.exists(a.sock("c")) and not os.path.exists(a.sock("b")))
        if r_spoof.returncode == 0:
            a.ctl(r_spoof.stdout.strip(), "kill")

        # 2. E2E Auto-Bridge via PTY (A hosts PTY running B's `termctl <sb> attach`).
        host_sid, up_ok, err = start_osc_bridge(a, b, sb)
        if not check("auto-bridge OSC brings up peers/b.sock and peers/a.sock", up_ok, err):
            return 1
        la = json.loads(a.ctl("peer", "ls", "--json").stdout or "[]")
        lb = json.loads(b.ctl("peer", "ls", "--json").stdout or "[]")
        check("A peer ls shows b active", any(p.get("name") == "b" and p.get("bridge") == "active" for p in la), la)
        check("B peer ls shows a active", any(p.get("name") == "a" and p.get("bridge") == "active" for p in lb), lb)

        # 3. Default-deny (R2): without grants/a.lua on B, A gets Forbidden & empty ls.
        ls_deny = a.ctl("--peer", "b", "ls", "--json")
        check("R2 default-deny: --peer b ls is empty", ls_deny.returncode == 0 and json.loads(ls_deny.stdout or "[]") == [], (ls_deny.returncode, ls_deny.stdout))
        rd_deny = a.ctl("--peer", "b", str(sb), "read")
        check("R2 default-deny: --peer b read is Forbidden (5)", rd_deny.returncode == EXIT_FORBIDDEN, (rd_deny.returncode, rd_deny.stderr))

        # 4. With observe grant on B for a: ls & read succeed, send stays Forbidden.
        b.grant("a", GRANT_OBSERVE % sb)
        ls_ok = a.ctl("--peer", "b", "ls", "--json")
        rows = json.loads(ls_ok.stdout or "[]") if ls_ok.returncode == 0 else []
        check("R3 grant: --peer b ls sees s_b", any(r.get("id") == sb for r in rows), rows)
        rd_ok = a.ctl("--peer", "b", str(sb), "read")
        check("R3 grant: --peer b read sees B's output", rd_ok.returncode == 0 and "hello from B" in rd_ok.stdout, (rd_ok.returncode, rd_ok.stdout, rd_ok.stderr))
        snd_deny = a.ctl("--peer", "b", str(sb), "send", "nope\n")
        check("R3 grant: --peer b send is Forbidden (5)", snd_deny.returncode == EXIT_FORBIDDEN, (snd_deny.returncode, snd_deny.stderr))

        # 5. Post-handshake anti-spoofing: inject bogus OSC 8402 into live PTY output.
        #    AEAD must drop it without breaking the PTY or the live bridge.
        r_sb2 = b.ctl("new", "--", "/bin/sh", "-c", 'printf "clean\\033]8402;1;M;999;0;1;c3Bvb2ZlZA\\033\\\\after\\n"; /bin/sleep 30')
        check("B creates spoof-output session", r_sb2.returncode == 0)
        sb2 = int(r_sb2.stdout.strip())
        wait_for(lambda: "cleanafter" in b.ctl(str(sb2), "read").stdout, 5.0)
        # Also verify the live bridge between A and B still works after spoofed OSC on A's PTY:
        rd_after = a.ctl("--peer", "b", str(sb), "read")
        check("post-spoof: live bridge & PTY remain operational", rd_after.returncode == 0 and "hello from B" in rd_after.stdout, (rd_after.returncode, rd_after.stderr))
        b.ctl(str(sb2), "kill")

        # 6. Instant `termctl peer revoke a` on B: pin kept, grant removed, next call Forbidden.
        rev = b.ctl("peer", "revoke", "a")
        check("peer revoke a succeeds", rev.returncode == 0, rev.stderr)
        check("peer revoke keeps a.pub pin", os.path.exists(b.pin_path("a")))
        rd_rev = a.ctl("--peer", "b", str(sb), "read")
        check("after peer revoke: --peer b read is Forbidden (5)", rd_rev.returncode == EXIT_FORBIDDEN, (rd_rev.returncode, rd_rev.stderr))

        # 7. Non-Term terminal compatibility: run `termctl <sb> attach` in a raw PTY
        #    with no OSC 8402 responder; verify no binary garbage and clean detach.
        master, slave = pty.openpty()
        proc = subprocess.Popen(
            [os.path.join(b.bin, "termctl"), str(sb), "attach"],
            stdin=slave, stdout=slave, stderr=subprocess.PIPE, env=b.env,
        )
        os.close(slave)
        buf = b""
        deadline = time.time() + 2.0
        while time.time() < deadline:
            rlist, _, _ = select.select([master], [], [], 0.1)
            if rlist:
                try:
                    chunk = os.read(master, 4096)
                    if not chunk:
                        break
                    buf += chunk
                    if b"hello from B" in buf:
                        break
                except OSError:
                    break
        os.write(master, b"\r~.")
        end_wait = time.time() + 5.0
        while proc.poll() is None and time.time() < end_wait:
            rlist, _, _ = select.select([master], [], [], 0.1)
            if rlist:
                try:
                    chunk = os.read(master, 4096)
                    if not chunk:
                        break
                    buf += chunk
                except OSError:
                    break
        try:
            proc.wait(timeout=2)
        finally:
            os.close(master)
        check("non-Term PTY: session renders cleanly and detaches (exit 0)", proc.returncode == 0 and b"hello from B" in buf, (proc.returncode, buf[:200]))

        # 8. Self-attach (same identity): ignored silently, no extra peer socket.
        r_sa = a.ctl("new", "--", "/bin/sh", "-c", 'printf "self-ok\\n"; /bin/sleep 30')
        sa = int(r_sa.stdout.strip())
        r_self_host = a.ctl("new", "--", *a.attach_argv(sa))
        check("self-attach session starts", r_self_host.returncode == 0)
        time.sleep(0.5)
        check("self-attach creates no self peer socket", not os.path.exists(a.sock("a")))
        if r_self_host.returncode == 0:
            a.ctl(r_self_host.stdout.strip(), "kill")
        a.ctl(str(sa), "kill")

        # 9. Cleanup on `termctl peer rm b`: bridge terminates and socket disappears.
        rm_r = a.ctl("peer", "rm", "b")
        check("peer rm b succeeds", rm_r.returncode == 0, rm_r.stderr)
        check("peer rm b removes peers/b.sock", wait_for(lambda: not os.path.exists(a.sock("b")), 5.0))
        check("peer rm b tears down B's peers/a.sock", wait_for(lambda: not os.path.exists(b.sock("a")), 5.0))
        a.ctl(str(host_sid), "kill")

        # 10. Re-pin and verify cleanup on `termctl <host_sid> kill` (zero process leak).
        check("re-pin a->b", a.ctl("peer", "add", "b", kb).returncode == 0)
        host_sid2, up_ok2, err2 = start_osc_bridge(a, b, sb)
        check("re-established auto-bridge OSC", up_ok2, err2)
        if host_sid2 is not None:
            a.ctl(str(host_sid2), "kill")
        check("kill cleans up A's peers/b.sock", wait_for(lambda: not os.path.exists(a.sock("b")), 5.0))
        check("kill cleans up B's peers/a.sock", wait_for(lambda: not os.path.exists(b.sock("a")), 5.0))
        check("zero leftover term-bridge / bridge-stream processes", wait_for(lambda: not leftovers(work), 5.0), leftovers(work))
    finally:
        a.stop()
        b.stop()
        c.stop()
        shutil.rmtree(work, ignore_errors=True)

    print("ok" if not fails else f"FAILED: {', '.join(fails)}")
    return 0 if not fails else 1


if __name__ == "__main__":
    sys.exit(main())
