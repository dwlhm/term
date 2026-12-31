# Linux Server Deployment

Term treats every machine identically: there is no separate "server edition", no listening TCP port, and no GUI dependency. Running Term on a Linux server simply means installing the headless stack (`termctl` + `libexec/term/{termd,term-bridge}`).

---

## 1. Install the Headless Stack

Download the prebuilt tarball for your server's architecture (`x86_64` or `aarch64`) from [GitHub Releases](https://github.com/dwlhm/term/releases):

```bash
VER="<version>"   # e.g. 0.5.0
ARCH="$(uname -m)"
curl -fsSLO "https://github.com/dwlhm/term/releases/download/v${VER}/term-headless-${VER}-linux-${ARCH}.tar.gz"
tar -xzf "term-headless-${VER}-linux-${ARCH}.tar.gz"
cd "term-headless-${VER}-linux-${ARCH}"

# User-local install (no root needed)
./install.sh --headless --prefix "$HOME/.local"

# Or system-wide
sudo ./install.sh --headless
```

### Expected On-Disk Layout

`termctl` spawns internal helpers from `../libexec/term/` relative to its own binary path so internal helpers stay off `$PATH`:

```text
<prefix>/
├── bin/
│   └── termctl
└── libexec/term/
    ├── termd
    ├── term-core       (hard link to termd)
    ├── term-holder     (hard link to termd)
    ├── term-history    (hard link to termd)
    └── term-bridge
```

Verify the installation:

```bash
termctl --version
termctl status
```

---

## 2. Session Lifecycle & Daemon Management

You do **not** need to write a systemd service to start Term:
- `termctl new` automatically spawns `term-core` and `term-holder` on demand.
- `termctl status` inspects the local daemon without spawning one.
- All local sockets live in `$TERM_SESSION_DIR` (defaults to `/tmp/term-<uid>`, `0700`, owner-only via Unix peer credentials).
- When the last session exits, the daemon shuts down cleanly after a short idle grace period (~3 s).

### Keeping Sessions Alive After SSH Logout (`systemd-logind`)

On Linux distributions with `KillUserProcesses=yes` in `/etc/systemd/logind.conf`, `systemd` terminates background user processes when your last SSH session closes. Enable lingering once for your user so detached Term sessions survive SSH disconnects:

```bash
loginctl enable-linger "$USER"
```

---

## 3. Running Isolated Session Sandboxes

If you run CI jobs or multiple independent workspaces on one server, isolate each daemon with `TERM_SESSION_DIR`:

```bash
export TERM_SESSION_DIR="/tmp/term-ci-$$"
termctl new --name build -- make test
termctl build wait --until exit -t 10m
termctl daemon stop --all
```

> **Path length limit:** the session dir must leave room for its longest socket name (`h.<8 hex>.sock`, 15 bytes) inside `sun_path` (104 bytes on macOS, NUL included), so on macOS the dir is at most **87 bytes**. A longer `TERM_SESSION_DIR` or `XDG_STATE_HOME` is refused with "too long for a unix socket" (an overly long `$HOME` falls back to `$TMPDIR/term-<uid>`). Keep it short (e.g. `/tmp/term-<tag>`).

---

## 4. Upgrading & Uninstalling

### Upgrade
1. Stop running sessions if you want the new daemon immediately (`termctl daemon stop --all`), or install the new tarball in place and restart the daemon when convenient.
2. Re-run `./install.sh --headless --prefix <same-prefix>` from the new release tarball.

### Uninstall
```bash
termctl daemon stop --all || true
./install.sh --uninstall --prefix "$HOME/.local"
```

---

## 5. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `termctl status` exits `2` (`no core`) | No daemon is running yet (normal before first `termctl new`) | Run `termctl new -- bash` to start a session and auto-spawn the daemon |
| Sessions disappear right after closing SSH | `systemd-logind` kills user background processes on logout | Run `loginctl enable-linger "$USER"` |
| Socket error / path too long | `$TERM_SESSION_DIR` + socket filename exceeds 103 bytes | Set a shorter `TERM_SESSION_DIR` (e.g. `/tmp/term-$UID`) |
| `termctl` cannot find `termd` or `term-bridge` | Binaries copied manually without preserving `libexec/term/` layout | Reinstall using `./install.sh --headless` |

---

## Next Steps

- [Remote Peers & SSH Auto-Bridge](remote-peers.md) — Access this server's sessions from your laptop with `termctl --peer <name>`.
- [Grants & `term.define`](../reference/grants.md) — Define fine-grained, time-bounded permissions for remote peers.
