"""term-bridge between two real machines: this host (node "mac", any OS) and a
Linux container on a docker host (node "linux"), the OSC 8402 auto-bridge
carried by a `termctl attach` to the container over `docker exec -it`
(docs/PROTOCOL.md; verbs: docs/internal/PEER_SPEC.md):

    DOCKER=~/.kiri/bin/docker python3 -I scripts/transport/termbridge_docker_test.py [bin]

The container (LINUX_IMAGE, nixos/nix by default; the nix store in the
docker volume term-nix, as make linux-check) gets the working tree as a
tar and runs `make headless` (termd, termctl, term-bridge) for Linux with
this repo's flake.lock toolchain (scripts/linux_env.sh). Keys are pinned
with `termctl peer add <name> <x25519:key>`. Checks:
  - the link comes up, a socket on each node;
  - this host reads a session running on Linux (its output says Linux),
    under the container's grant for mac, and the container's audit names
    principal mac, remote; another session there is Forbidden, and so is
    creating one;
  - the container reads a session on this host under this host's grant
    for linux;
  - `peer ls` on each node shows the bridge active;
  - `peer rm linux` ends the link: exit 0, both sockets gone.
The container is removed at the end, pass or fail. Exit 0 when every
check passes.
"""
import json
import os
import shlex
import subprocess
import sys
import tempfile
import time

DOCKER = os.path.expanduser(os.environ.get("DOCKER", "docker"))
IMAGE = os.environ.get("LINUX_IMAGE", "nixos/nix")
TOOLCHAIN = ("odin clang gnumake python3 coreutils lsof procps gnused gnugrep rustc cargo").split()
GRANT = 'return term.define {\n  allow = {\n    observe = {sessions = {%d}, expiry = "1h"},\n  },\n}\n'
EXIT_FORBIDDEN = 5
BUILD_TIMEOUT_S = 1800
LINUX_ROOT = "/tb"  # node linux's dirs; short: socket paths must fit sun_path
LINUX_ENV = {"XDG_CONFIG_HOME": LINUX_ROOT + "/cfg", "TERM_SESSION_DIR": LINUX_ROOT + "/s",
             "TMPDIR": LINUX_ROOT + "/tmp", "PATH": "/bin:/usr/bin", "TERM_CORE_GRACE_MS": "300"}
LINUX_BIN = "/src/bin"
SCRIPT = "read x; sleep 300"

fails = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else ": " + str(detail)), flush=True)
    if not ok:
        fails.append(name)
    return bool(ok)


def wait_for(fn, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(0.1)
    return fn()


class Linux:
    """Node linux: a container on the docker host."""

    def __init__(self):
        self.name = "term-bridge-%d" % os.getpid()

    def docker(self, *args, input=None, timeout=60):
        return subprocess.run([DOCKER, *args], input=input, capture_output=True, timeout=timeout)

    def start(self, repo):
        r = self.docker("run", "-d", "--rm", "--name", self.name, "-v", "term-nix:/nix",
                        "-e", "NIX_CONFIG=experimental-features = nix-command flakes", IMAGE, "sleep", "infinity",
                        timeout=300)
        if r.returncode != 0:
            return r.stderr.decode()
        files = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=repo,
                               capture_output=True, check=True).stdout.split(b"\0")
        files = [f for f in files if f and os.path.exists(os.path.join(repo, f.decode()))]
        tar = subprocess.run(["tar", "--null", "-T", "-", "-cf", "-"], cwd=repo, input=b"\0".join(files),
                             capture_output=True, check=True).stdout
        r = self.docker("exec", "-i", self.name, "sh", "-c", "mkdir -p /src && tar x -C /src", input=tar, timeout=300)
        if r.returncode != 0:
            return r.stderr.decode()
        pkgs = " ".join("nixpkgs#" + p for p in TOOLCHAIN)
        build = ("cd /src && nix shell --inputs-from . %s -c sh -c "
                 "'export TMPDIR=/tmp/tq; . scripts/linux_env.sh && make headless'" % pkgs)
        r = self.docker("exec", self.name, "sh", "-c", build, timeout=BUILD_TIMEOUT_S)
        if r.returncode != 0:
            return (r.stdout + r.stderr).decode()[-2000:]
        self.sh("mkdir -p %s/tmp && chmod 700 %s" % (LINUX_ROOT, LINUX_ROOT))
        return None

    def exec_argv(self, *argv, stdin=False, tty=False):
        env = []
        for k, v in LINUX_ENV.items():
            env += ["-e", "%s=%s" % (k, v)]
        flags = (["-i"] if stdin else []) + (["-t"] if tty else [])
        return [DOCKER, "exec", *flags, *env, self.name, *argv]

    def run(self, prog, *args, timeout=30):
        return subprocess.run(self.exec_argv(os.path.join(LINUX_BIN, prog), *args), capture_output=True, text=True,
                              timeout=timeout)

    def sh(self, script):
        return subprocess.run(self.exec_argv("sh", "-c", script), capture_output=True, text=True, timeout=60)

    def exists(self, path):
        return self.sh("test -e %s" % shlex.quote(path)).returncode == 0

    def grant(self, peer, text):
        d = LINUX_ENV["XDG_CONFIG_HOME"] + "/term/grants"
        self.sh("mkdir -p %s && chmod 0700 %s && printf %%s %s > %s/%s.lua && chmod 0600 %s/%s.lua" % (d, d, shlex.quote(text), d, peer, d, peer))

    def attach_argv(self, sid):
        return self.exec_argv(os.path.join(LINUX_BIN, "termctl"), str(sid), "attach", stdin=True, tty=True)

    def sock(self, peer):
        return LINUX_ENV["TERM_SESSION_DIR"] + "/peers/" + peer + ".sock"

    def stop(self):
        self.docker("rm", "-f", self.name, timeout=60)


class Mac:
    """Node mac: this host, in its own dirs."""

    def __init__(self, bin_dir, root):
        self.bin = bin_dir
        os.makedirs(os.path.join(root, "tmp"))
        self.env = dict(os.environ, XDG_CONFIG_HOME=os.path.join(root, "cfg"), TERM_SESSION_DIR=os.path.join(root, "s"),
                        TMPDIR=os.path.join(root, "tmp"), TERM_CORE_GRACE_MS="300")
        self.env.pop("TERM_SESSION_ID", None)
        self.env.pop("TERM_PEER", None)

    def run(self, prog, *args, timeout=30):
        return subprocess.run([os.path.join(self.bin, prog), *args], env=self.env, capture_output=True, text=True,
                              timeout=timeout)

    def grant(self, peer, text):
        d = os.path.join(self.env["XDG_CONFIG_HOME"], "term", "grants")
        os.makedirs(d, mode=0o700, exist_ok=True)
        os.chmod(d, 0o700)
        path = os.path.join(d, peer + ".lua")
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o600)

    def sock(self, peer):
        return os.path.join(self.env["TERM_SESSION_DIR"], "peers", peer + ".sock")

    def stop(self):
        self.run("termctl", "daemon", "stop", "--all")


def session(node, line):
    r = node.run("termctl", "new", "--", "/bin/sh", "-c", line + "; " + SCRIPT)
    return int(r.stdout.strip()) if r.returncode == 0 and r.stdout.strip().isdigit() else None


def read_text(node, peer, sid):
    r = node.run("termctl", "--peer", peer, str(sid), "wait", "--until", "text:marker", "-t", "10")
    if r.returncode == 0:
        r = node.run("termctl", "--peer", peer, str(sid), "read")
    return r.returncode, r.stdout + r.stderr


def checks(mac, linux):
    key_mac = mac.run("termctl", "peer", "id").stdout.split("\n")[0]
    key_linux = linux.run("termctl", "peer", "id").stdout.split("\n")[0]
    if not check("both nodes have an identity", key_mac.startswith("x25519:") and key_linux.startswith("x25519:"),
                 (key_mac, key_linux)):
        return
    mac.run("termctl", "peer", "add", "linux", key_linux)
    linux.run("termctl", "peer", "add", "mac", key_mac)

    on_linux = session(linux, "uname -s; echo marker")
    other = session(linux, "echo other")
    on_mac = session(mac, "uname -s; echo marker")
    if not check("a session on each node", None not in (on_linux, other, on_mac), (on_linux, other, on_mac)):
        return
    linux.grant("mac", GRANT % on_linux)
    mac.grant("linux", GRANT % on_mac)

    r_host = mac.run("termctl", "new", "--", *linux.attach_argv(on_linux))
    host_sid = int(r_host.stdout.strip()) if r_host.returncode == 0 and r_host.stdout.strip().isdigit() else None
    try:
        up = host_sid is not None and wait_for(lambda: os.path.exists(mac.sock("linux")) and linux.exists(linux.sock("mac")), 60)
        if not check("the auto-bridge OSC link comes up (a socket on each node)", up, r_host.stderr):
            return
        code, text = read_text(mac, "linux", on_linux)
        check("mac reads the session on linux", code == 0 and "Linux" in text, (code, text[-400:]))
        r = mac.run("termctl", "--peer", "linux", str(other), "read")
        check("another session there is Forbidden", r.returncode == EXIT_FORBIDDEN, (r.returncode, r.stderr))
        r = mac.run("termctl", "--peer", "linux", "new", "--", "/bin/true")
        check("and so is creating one", r.returncode == EXIT_FORBIDDEN, (r.returncode, r.stderr))
        code, text = read_text(linux, "mac", on_mac)
        uname = subprocess.run(["uname", "-s"], capture_output=True, text=True).stdout.strip()
        check("linux reads the session on mac", code == 0 and uname in text, (code, text[-400:]))
        log = [json.loads(l) for l in linux.run("termctl", "grant", "log", "--json").stdout.splitlines() if l.strip()]
        check("linux's audit names principal mac, Remote",
              any(e.get("event") == "narrow" and e.get("principal") == "mac" and e.get("remote") for e in log), log[-3:])

        st = json.loads(mac.run("termctl", "peer", "ls", "--json").stdout or "[]")
        check("peer ls on mac shows active bridge to linux", any(p.get("name") == "linux" and p.get("bridge") == "active" for p in st), st)
        ls = json.loads(linux.run("termctl", "peer", "ls", "--json").stdout or "[]")
        check("peer ls on linux shows active bridge to mac", any(p.get("name") == "mac" and p.get("bridge") == "active" for p in ls), ls)
        rm = mac.run("termctl", "peer", "rm", "linux")
        check("peer rm linux sends GOAWAY and exits 0", rm.returncode == 0, rm.stderr)
        check("mac's socket is gone", wait_for(lambda: not os.path.exists(mac.sock("linux")), 10))
        check("linux's socket is gone", wait_for(lambda: not linux.exists(linux.sock("mac")), 10))
        mac.run("termctl", str(host_sid), "kill")
    finally:
        if host_sid is not None:
            mac.run("termctl", str(host_sid), "kill")


def main():
    repo = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    bin_dir = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(repo, "bin"))
    linux = Linux()
    work = tempfile.mkdtemp(prefix="tbd-", dir="/tmp")
    mac = Mac(bin_dir, os.path.join(work, "m"))
    try:
        print("container %s: building term for Linux (the first run downloads the toolchain)" % linux.name, flush=True)
        why = linux.start(repo)
        if check("the container builds termd, termctl and termbridge", why is None, why):
            checks(mac, linux)
    finally:
        mac.stop()
        linux.stop()
    print("all passed" if not fails else "%d failed" % len(fails))
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
