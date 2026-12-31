<div align="center">
  <img src="logo.svg" alt="Term Logo" width="128" height="128" />
  <h1>Term</h1>
  <p><strong>Every modern terminal feature, kept intact inside sessions that never die.</strong></p>

  [![CI](https://github.com/dwlhm/term/actions/workflows/ci.yml/badge.svg)](https://github.com/dwlhm/term/actions/workflows/ci.yml)
  [![Docs](https://img.shields.io/badge/Docs-GitHub%20Pages-blue.svg)](https://dwlhm.github.io/term/docs/)
  [![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
  [![Platform](https://img.shields.io/badge/Platform-macOS%20App%20%7C%20Linux%20Headless-brightgreen.svg)]()
</div>

---

**Term** is an open-source terminal emulator built in Odin and Rust whose sessions live outside the window. Close `Term.app`, disconnect from SSH, or switch machines—your shells, scrollback, and modern terminal protocols stay intact without an in-band multiplexer like `tmux` stripping escape sequences or breaking native copy and scrollback.

The same headless engine (`termctl` + `termd` + `term-bridge`) runs with zero GUI dependencies on Linux servers (`x86_64`, `aarch64`) and attaches from `Term.app` (macOS Apple Silicon) or any existing terminal.

## Highlights

- **Modern terminal protocols, intact** — Kitty Graphics & Keyboard, Sixel, OSC 8 hyperlinks, OSC 52 clipboard, OSC 133 shell integration, OSC 7501 program status, Synchronized Output (`?2026`), and full Unicode/CJK/emoji shaping—with no multiplexer layer eating sequences in the middle.
- **Native persistent sessions — no `tmux` layer** — `termd` (`term-holder` + `term-core`) owns PTYs, VT state, and O(1) ring-buffer scrollback independently of any window. Close `Term.app` or detach over SSH (`Enter` then `~.`) and pick up where you left off.
- **Remote peers & Linux servers (self-hosted, MIT)** — Run the headless engine on Linux (`x86_64`, `aarch64`) and bridge machines symmetrically over SSH/PTY via X25519 keys and Noise `XX_25519_ChaChaPoly_SHA256` (`OSC 8402`) with default-deny Lua grants (`term.define`)—no accounts, telemetry, or open ports.
- **Structured automation & reactive status** — Read command blocks non-destructively (`--last`, `--block`), wait on real state transitions (`wait --while running`, `wait --until finish | prompt | idle | blocked | exit | text:<regex>`), hold exclusive input leases, and script workflows in sandboxed Lua (`termctl program`)—for builds, servers, or coding agents.
- **Zero-alloc hot path & chrome on demand** — Pre-allocated rings, hierarchical damage tracking, 0 Hz idle wakeups, and a retained wgpu/Metal GPU composer in `Term.app` where tabs, popups, search, and settings appear only when asked.

---

## Quick Install

### macOS (Apple Silicon)

Download **`Term.dmg`** (or `term-macos-arm64.tar.gz`) from [GitHub Releases](https://github.com/dwlhm/term/releases) and drag `Term.app` to `/Applications`.

### Linux Server / Headless (`x86_64` & `aarch64`)

Prebuilt tarballs require no GUI libraries, Rust, Odin, or Nix:

```bash
VER="<version>"   # see GitHub Releases
ARCH="$(uname -m)"
curl -fsSLO "https://github.com/dwlhm/term/releases/download/v${VER}/term-headless-${VER}-linux-${ARCH}.tar.gz"
tar -xzf "term-headless-${VER}-linux-${ARCH}.tar.gz"
cd "term-headless-${VER}-linux-${ARCH}"
./install.sh --headless --prefix "$HOME/.local"   # or: sudo ./install.sh --headless
```

> For building from source, Gatekeeper notes, and custom prefixes, see the [Installation Guide](docs/getting-started/install.md).

---

## 60-Second Quickstart

```bash
# Start a named persistent session (auto-spawns the local daemon)
termctl new --name dev -- bash

# Attach interactively from any terminal (detach with: Enter then ~.)
termctl dev attach

# Drive and inspect a session non-destructively
m=$(termctl dev send "uname -a" --key Enter --mark)
termctl dev wait --until finish --since "$m"
termctl dev read --last

# List live sessions and daemon status
termctl ls
termctl status
```

To connect your laptop to a Linux server over SSH and run `termctl --peer prod ls`, see [Remote Peers Guide](docs/guides/remote-peers.md).

---

## Documentation

| Section | Start Here |
|---|---|
| **Getting Started** | [Installation](docs/getting-started/install.md) · [Quickstart](docs/getting-started/quickstart.md) |
| **Guides** | [Linux Server Deployment](docs/guides/server.md) · [Remote Peers & SSH Auto-Bridge](docs/guides/remote-peers.md) · [Lua Programs](docs/guides/lua-programs.md) |
| **Reference** | [`termctl` CLI Reference](docs/reference/cli.md) · [`term` (window) CLI](docs/reference/term.md) · [Grants & `term.define`](docs/reference/grants.md) · [Wire Protocol](docs/PROTOCOL.md) |
| **Architecture** | [Architecture & Security Overview](docs/architecture/overview.md) · [Benchmarks](docs/benchmarks/comparative.md) · [IPC Baseline](docs/benchmarks/ipc-baseline.md) |

Browse the full [Documentation Hub](docs/README.md). Offline docs are also bundled in the CLI via `termctl docs`.

---

## License

MIT License — Copyright (c) 2026 dwlhm. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
