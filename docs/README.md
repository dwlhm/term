# Term Documentation

Term documentation is organized into four sections so you can jump straight to what you need:

## Getting Started
Learn how to install Term and run your first sessions.
- [Installation](getting-started/install.md) — Prebuilt binaries for Linux headless servers (`x86_64`, `aarch64`), macOS (`Term.app`), and building from source.
- [Quickstart](getting-started/quickstart.md) — Create, attach, detach, inspect, and automate sessions in 5 minutes.

## How-To Guides
Task-oriented guides for real workflows.
- [Linux Server Deployment](guides/server.md) — Install, verify, persist sessions across SSH disconnects, upgrade, and troubleshoot on Linux servers.
- [Remote Peers & SSH Auto-Bridge](guides/remote-peers.md) — Connect local and remote Term nodes using X25519 keys, Noise `XX`, and default-deny grants.
- [Lua Programs](guides/lua-programs.md) — Write pure effect-based Lua programs (`term.define`) to orchestrate TUIs and agents.

## Reference
Exact command syntax, contracts, and wire specifications.
- [`termctl` CLI Reference](reference/cli.md) — Global flags, commands, per-session actions, exit codes, and environment variables.
- [`term` CLI Reference](reference/term.md) — The window's helper: show, focus and arrange sessions, tabs and groups in Term.app.
- [Grants & `term.define`](reference/grants.md) — Declarative authorization schema (`spawn`, `observe`, `act`, `shape`, `kill`), selectors, and expiry rules.
- [Session Wire Protocol](PROTOCOL.md) — Binary IPC framing, OSC extensions (`8400`, `8402`, `7501`), and bridge stream protocol.

## Architecture & Engineering
Design principles, security boundaries, and reproducible benchmarks.
- [Architecture & Security Overview](architecture/overview.md) — Process separation (`holder` / `core` / `history` / `bridge`), security invariants, and zero-alloc design.
- [Benchmarks](benchmarks/comparative.md) — Automated `Makefile` benchmark suites and local `vtebench` / Instruments methodology.
- [IPC Baseline](benchmarks/ipc-baseline.md) — Recorded session-tier throughput, latency, and fault-isolation baselines.
- [Internal Specs & Backlog](https://github.com/dwlhm/term/tree/main/docs/internal) — Phase specifications, sprint notes, and engineering rulebooks for contributors.

---

> **Offline CLI docs:** Every installation includes built-in documentation via `termctl docs [session | peer | grant | daemon | program | define | osc]`.
