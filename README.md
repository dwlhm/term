<div align="center">
  <img src="logo.svg" alt="Term Logo" width="128" height="128" />
  <h1>Term</h1>
  <p><strong>Headless distributed session engine and GPU-accelerated terminal emulator, built in Odin and Rust.</strong></p>

  [![CI](https://github.com/dwlhm/term/actions/workflows/ci.yml/badge.svg)](https://github.com/dwlhm/term/actions/workflows/ci.yml)
  [![Docs](https://img.shields.io/badge/Docs-GitHub%20Pages-blue.svg)](https://dwlhm.github.io/term/docs/)
  [![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
  [![Platform](https://img.shields.io/badge/Platform-macOS%20%7C%20Linux%20Headless-brightgreen.svg)]()
</div>

---

**Term** separates terminal sessions from their viewer. A lightweight headless engine (`termctl` + `termd` + `term-bridge`) owns PTYs, parses VT state, persists scrollback, and bridges remote machines over authenticated in-band SSH tunnels—working from any terminal (Ghostty, iTerm2, WezTerm, SSH, CI, or Linux servers). **`Term.app`** is an optional native macOS Metal GPU viewer on top of the same engine.

## Highlights

- **Headless-first & viewer-agnostic** — Run full persistent sessions on Linux servers (`x86_64`, `aarch64`) with zero GUI dependencies. Attach from any terminal (`termctl <id> attach`) or detach cleanly (`Enter` then `~.`).
- **Symmetric peer bridging (WireGuard model)** — No server/client roles, IPs, or open ports. Nodes identify by X25519 public keys, auto-bridge over any SSH/PTY transport via Noise `XX_25519_ChaChaPoly_SHA256` (`OSC 8402`), and enforce default-deny Lua contracts (`term.define`).
- **Structured session automation** — Non-destructive screen/block reading (`--last`, `--block`), reactive waiting (`--until finish | idle | blocked | exit | text:<regex>`), exclusive input leases, and sandboxed Lua programs (`termctl program`).
- **Zero-alloc hot path & modern VT** — O(1) ring-buffer scrollback, Kitty Graphics, Sixel, Kitty Keyboard, OSC 8/133/7501, Synchronized Output (`?2026`), and adaptive 3-strategy Metal GPU rendering in `Term.app`.

---

## Quick Install

### Linux Server / Headless (`x86_64` & `aarch64`)

Prebuilt tarballs require no GUI libraries, Rust, Odin, or Nix:

```bash
VER="<version>"   # e.g. 0.5.0 — see GitHub Releases
ARCH="$(uname -m)"
curl -fsSLO "https://github.com/dwlhm/term/releases/download/v${VER}/term-headless-${VER}-linux-${ARCH}.tar.gz"
tar -xzf "term-headless-${VER}-linux-${ARCH}.tar.gz"
cd "term-headless-${VER}-linux-${ARCH}"
./install.sh --headless --prefix "$HOME/.local"   # or: sudo ./install.sh --headless
```

### macOS (Apple Silicon)

Download **`Term.dmg`** (or `term-macos-arm64.tar.gz`) from [GitHub Releases](https://github.com/dwlhm/term/releases) and drag `Term.app` to `/Applications`.

> For building from source, Gatekeeper notes, and custom prefixes, see the [Installation Guide](docs/getting-started/install.md).

---

## 60-Second Quickstart

```bash
# Start a named background session (auto-spawns the local daemon)
termctl new --name dev -- bash

# Attach interactively from any terminal (detach with: Enter then ~.)
termctl dev attach

# Drive and inspect a session non-destructively
termctl dev send "uname -a" --key Enter
termctl dev read --until finish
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
| **Architecture** | [Architecture & Security Overview](docs/architecture/overview.md) · [Comparative Benchmarks](docs/benchmarks/comparative.md) |

Browse the full [Documentation Hub](docs/README.md). Offline docs are also bundled in the CLI via `termctl docs`.

---

## License

MIT License — Copyright (c) 2026 dwlhm. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
