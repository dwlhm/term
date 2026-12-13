# term CLI

`term` runs in three processes: the **holder** owns PTYs and child processes,
the **core** parses every session and serves clients over a unix socket
(`$TERM_SESSION_DIR`, default `/tmp/term-<uid>`), and **viewers** (the window,
the CLI) show or drive sessions. Sessions outlive the window.

The CLI documents itself, so this file only says where to look:

| What | Where |
|---|---|
| Commands (`termctl`, `termd`, `term`, `termbridge`) | `termctl --help` · `termd --help` · `term --help` · `termbridge --help` |
| One client verb | `termctl <verb> --help` |
| Programs (`termctl run`, `termctl program`) | [`docs/PROGRAM.md`](PROGRAM.md) |
| Guide for AI agents | `termctl skill show` (installed by `termctl skill setup`) |
| The socket protocol (any program can use it) | [`docs/PROTOCOL.md`](PROTOCOL.md) |

Global options come before the verb: `termctl [--peer <name>] [--session-dir <dir>] <verb> …`.
`--session-dir` uses `<dir>` instead of `$TERM_SESSION_DIR` for this run (and for a core it
starts). `--peer <name>` (or `$TERM_PEER`) makes every link go to
`$TERM_SESSION_DIR/peers/<name>.sock`, the socket a peer link of termbridge exposes, instead of
`core.sock`; termctl speaks the same session link to it and never starts a core for a peer. A
missing peer socket is "no core" (exit 2, also for `ls`); `read --block` exits 2 under a peer,
since the history tier is not linked.

A person's terminal shows a session the way `docker attach` does, without Term.app:
- `termctl attach <id|name>` shows the session in this terminal (SSH, tmux, any terminal); Enter
  then `~.` detaches and the session keeps running (`~~` types one `~`). It needs a terminal on
  stdin (exit 2 otherwise, before any core is reached). Exits 0 detached · 4 the session ended ·
  2 no terminal or no core · 1 the link broke.
- `termctl new -it [-- prog…]` makes the session and attaches this terminal to it instead of
  printing the id; without a terminal it exits 2 and makes no session.
- `termctl new --contract c.lua [--allow class:field=value,…]… [--as name] -- prog…` makes a
  confined session (PROTOCOL.md "Confined sessions"): every process of it, and every session those
  start, acts under that contract as `--as` (default: `name` in the `term.define` file or the program's basename), cut by what the
  caller has. A client without
  the local grant always confines the sessions it starts to its own grant. `--as` alone, or a
  contract that does not load, exits 2 before any core is reached.
- `term attach <id|name>` opens the session in a new tab of Term.app (starting it when none runs).

Interacting with another session uses non-invasive reading and atomic sending:
- A session ref is its numeric id, the exact name given to `termctl new --name`, or `.` (resolved to `$TERM_SESSION_ID`). Names must be unique among live sessions and cannot collide with the 10 reserved global verbs or `.`; an unknown name exits 1, an ambiguous one exits 2.
- `termctl <id|name|.> read --until finish` waits reactively for the next command finish (repeatable `--until`: `prompt`, `running`, `blocked`, `idle` (agent reported idle), `finish`, `exit`, `idle:<dur>` (quiet time), `text:<regex>`). `blocked` and `idle` are watched by the core itself (WATCH, link 0.18.0): a state that lasts only a moment is still seen.
- `termctl ls [--peer | --grant | --program | --all] [--json]` lists sessions (default) or peers, grants, and programs; session rows show `STATE`, `NAME`, `APP` and `MSG` (the foreground program's own OSC 7501 report); a permission prompt appears as `blocked (permission)`.
- `termctl <id|name|.> read --last` retrieves clean command output.
- `termctl <id|name|.> send "command" --key Enter` sends input directly to the PTY.
- `termctl <id|name|.> mouse click|scroll <col> <row> [--button left|middle|right] [--up|--down]` sends mouse input as a real mouse would. A click needs mouse reporting (exits 5 otherwise). A scroll goes where the GUI's wheel goes (one table, `input_encode.wheel_route`): a wheel report when the program reports the mouse; else, on the alternate screen under `?1007` (on by default), cursor up/down (`CSI A`/`B`, `SS3 A`/`B` under DECCKM). It exits 5 with the reason when `?1007 l` leaves the wheel nothing to send, or on the main screen without mouse reporting, where the wheel scrolls a viewer's view into history: the view belongs to the viewer, so `termctl` never moves it.
- `termctl <id|name|.> lease [--pass] [--json]` holds an exclusive input lease in the foreground, streaming lease events until SIGINT/SIGTERM or stdin EOF (releases with flush).
- `term view|group|tab|pane …` control the window layout of the running Term.app over its local `ctl.sock` (`term --help`).
- `termctl program run <file.lua|name> [args…]`, `termctl program check <file.lua|name>`, and `termctl program ls` manage Lua programs declared with `term.define{…}` (see [TERMCTL_SPEC.md](TERMCTL_SPEC.md) & [PROGRAM.md](PROGRAM.md)).
- `termctl status [--json]`, `termctl daemon stop --all`, `termctl daemon kick <client-id>`, and `termctl grant <ls|allow|revoke|check|log>` manage the local daemon, clients, and grants (see [GRANT_SPEC.md](GRANT_SPEC.md)). `termd` is an internal helper (off `$PATH`).
- Named grants live in `$XDG_CONFIG_HOME/term/grants/<name>.lua` (dir 0700, file 0600) as `term.define{…}` files: `termctl grant allow <file.lua> [--replace]` validates in a pure sandbox and requires OS authentication before writing atomically; `termctl grant revoke <client-id>` disconnects a client immediately without OS auth; `termctl grant check [--json] [file.lua…]` validates grants and flags expired files; `termctl grant log [--client <id|name>] [-n <N>] [--json]` inspects audit entries.
- `termctl peer <id|add|revoke|rm|ls>` manages pinned peers (`$XDG_CONFIG_HOME/term/bridge/peers/<name>.pub`, StrictModes `0600`) via the internal `term-bridge` helper (see [PEER_SPEC.md](PEER_SPEC.md)). When two pinned Term nodes meet over a PTY (e.g. `termctl <id> attach` over SSH), they auto-bridge over authenticated in-band `OSC 8402` (Noise `XX_25519_ChaChaPoly_SHA256` + stream mux), exposing `$TERM_SESSION_DIR/peers/<name>.sock` for `termctl --peer <name> …`.
- `termd bridge-stream <name>` is invoked by `term-bridge` for each inbound stream of peer `<name>`: stdin/stdout carry one session link starting with HELLO, acting as principal `<name>`, Remote, under `grants/<name>.lua` (default-deny when absent, broken, or expired). See [PROTOCOL.md](PROTOCOL.md#bridge-stream-one-inbound-stream-of-a-linked-peer). Exit codes: 0 ended, 1 no HELLO in time or no core, 2 bad name, 5 HELLO refused.
- `term client attach <scheme>:<target> <id> [--tty]` shows a session of another machine through a `term-adapter-<scheme>` helper ([term-contrib](https://github.com/dwlhm/term-contrib); see `docs/PROTOCOL.md`, "Remote helpers"). For peer access, use `termctl peer` and `termctl --peer <name>`.

Every program in a session gets `TERM_SESSION_ID=<id>`; `observe` and `read`
default to it; a request it sends comes from it, and `next`, `answer` and
`progress` act on it. Exit codes: 0 ok · 1 error (or a request failed or was
cancelled) · 2 no session core · 3 timed out · 4 the session ended first ·
5 rejected.

## Orchestrating agents in background sessions

An agent can spawn other agents as background sessions and let them report back:

1. Start the child:

   ```bash
   termctl new --name reviewer -d ~/project/repo -- claude "review the diff"
   ```

   A nonempty `--name` is a unique, reusable handle for the same session, so
   `termctl reviewer read` works wherever `termctl <id> read` did. A second live
   `reviewer` is refused.

   Run agents in interactive mode with an initial prompt (`claude "…"`,
   `opencode --auto --prompt "…"`). Interactive agents report their own status
   (OSC 7501), so `termctl ls` shows `running`, `idle` or `blocked (permission)`
   and the APP column names the agent. Headless modes (`claude -p`,
   `opencode run`) report nothing, so they only show `running` until they exit.
   Claude Code's first trust-this-folder and permission screens are not reported either.

2. Wait for the child, then read it. The parent pulls; the child never types
   into the parent, and term types nothing into any session on its own, so all
   input a session gets is from a person or from a client that chose to send it:

   ```bash
   termctl read reviewer --until idle --until blocked --until exit -t 10m  # one call, no polling
   termctl read reviewer --last      # clean output of the last command
   termctl read reviewer -n 40       # same, plus 40 lines of history
   ```

   The core watches `idle`, `blocked` and `exit` itself, so a state that lasts
   only a moment is still seen.

3. Check children without waiting:

   ```bash
   termctl ls                        # state per session: running | blocked | idle | prompt | exit
   ```
