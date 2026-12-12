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
  start, acts under that contract as `--as` (default: the program's basename), cut by what the
  caller has. `--allow` takes `termctl guest`'s specs; both together intersect. A client without
  the local grant always confines the sessions it starts to its own grant. `--as` alone, or a
  contract that does not load, exits 2 before any core is reached.
- `term attach <id|name>` opens the session in a new tab of Term.app (starting it when none runs).

Interacting with another session uses non-invasive reading and atomic sending:
- A session ref is its numeric id or the exact name given to `termctl new --name`. Names must be unique among live sessions; an unknown name exits 1, an ambiguous one exits 2.
- `termctl read [id|name] --until finish` waits reactively for the next command finish (repeatable `--until`: `prompt`, `running`, `blocked`, `idle` (agent reported idle), `finish`, `exit`, `idle:<dur>` (quiet time), `text:<regex>`). `blocked` and `idle` are watched by the core itself (WATCH, link 0.18.0): a state that lasts only a moment is still seen.
- `termctl ls` shows `STATE` and, after the older columns, `NAME`, `APP` and `MSG` (the foreground program's own OSC 7501 report); a permission prompt appears as `blocked (permission)`.
- `termctl read [id|name] --last` retrieves clean command output.
- `termctl send [id|name] "command" --key Enter` sends input directly to the PTY.
- `termctl mouse [id|name] click|scroll <col> <row> [--button left|middle|right] [--up|--down]` sends mouse input as a real mouse would. A click needs mouse reporting (exits 5 otherwise). A scroll goes where the GUI's wheel goes (one table, `input_encode.wheel_route`): a wheel report when the program reports the mouse; else, on the alternate screen under `?1007` (on by default), cursor up/down (`CSI A`/`B`, `SS3 A`/`B` under DECCKM). It exits 5 with the reason when `?1007 l` leaves the wheel nothing to send, or on the main screen without mouse reporting, where the wheel scrolls a viewer's view into history: the view belongs to the viewer, so `termctl` never moves it.
- `termctl lease [id|name] [--pass] [--json]` holds an exclusive input lease in the foreground, streaming lease events until SIGINT/SIGTERM or stdin EOF (releases with flush).
- `term view|group|tab|pane …` control the window layout of the running Term.app over its local `ctl.sock` (`term --help`).
- `termctl run <program>` runs a term program (a Lua file returning `term.program{…}`); `termctl program ls` lists them.
- `termd status`, `termd grant ls`, `termd kick <client>`, and `termd stop --all` manage the local daemon and clients.
- Named grants live in the owner's config dir (`$XDG_CONFIG_HOME/term/grants`, default `~/.config/term/grants`) as Lua `term.contract{}` files (dir 0700, file 0600): `termd grant allow <nama> [--class k] [--for d | --always] [--replace] [--session id... | --unlink-session id...]` asks the OS to authenticate before writing, `termd grant check [--json] [file.lua]...` evaluates them, and `termd grant remove <nama>` deletes one without auth. `termd grant ls [--json]` shows both connected clients and these files. Without flags `allow` grants `observe:sessions=any` for 24h; `--always` omits the deadline.
- `--session <id>` (repeatable) links an already-existing owner session to a named grant: every session class in the file gains that id, so the guest may use its own sessions **plus** the linked ones (G-L7). The id must exist in the current owner's `MSG_LIST`; the core must be reachable and OS auth must succeed before the file is rewritten atomically. `--unlink-session <id>` removes a linked id (a narrowing, so no OS auth); both flags reject an unknown grant with exit 1 and cannot be combined with creation flags. `termd grant ls --json` reports the linked ids per grant.
- An SSH guest enters through a named grant: `termctl guest <g>` is meant for an `authorized_keys`
  forced command, e.g.
  `command="termctl guest laptop-b",no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding ssh-ed25519 … rekan`.
  It loads the owner's file `<g>.lua`, narrows its own core connection once as principal `<g>` and
  bridges stdin/stdout to the core — with no OS auth (the TTY is the guest's) and no new core. The
  name comes from argv, never from `SSH_ORIGINAL_COMMAND`. The far end speaks the same pipe protocol
  in [PROTOCOL.md](PROTOCOL.md#ssh-guest-a-session-link-over-a-pipe): a
  `term-stdio 1 <link version> <observe|control>` preamble, then session-link frames. The guest runs
  `ssh -T owner@host` (the forced command) and speaks frames on that pipe with a session-link
  client; term-contrib `clients/sync_tty.py` renders such a link when the client has handed it a
  socket. Exits 0 pipe/core ended · 1 grant or core missing · 2 bad argument or broken grant ·
  5 forbidden or expired. All decisions appear in `termd grant log`.
- `termbridge` links two machines (docs/SPEC.md §4). `termbridge id [--json]` prints this node's key (`x25519:…`) and fingerprint; `termbridge peer add <name> <key> [--replace]`, `peer ls [--json]`, `peer rm <name>` keep the pins in `$XDG_CONFIG_HOME/term/bridge` (0600; files others could read or change are refused). `termbridge link <name> -- <adapter cmd…>` runs the adapter (e.g. `ssh -T host termbridge accept --peer laptop`) and checks the peer's key against its pin; once linked, `$TERM_SESSION_DIR/peers/<name>.sock` reaches the peer (`termctl --peer <name> …`), on both sides. Pairing pins a peer without copying keys by hand: on the peer, its human runs `termbridge pair-wait <name>` in a terminal of their own; here, `termbridge pair <name> -- <adapter>` where the adapter runs `termbridge pair-accept <name>` on the peer (e.g. `ssh -T host termbridge pair-accept laptop`). Both terminals show a code (Matrix `m.sas.v1`, three numbers); each human says whether the two match, and only after both say yes does each side pin the other's key (120 s unless `--timeout`; a pinned name needs `--replace`). The code never goes through the adapter. `termbridge adapter test [--timeout <s>] -- <adapter cmd…>` checks a command before you rely on it: nothing on its stdout before termbridge's preamble (a login banner fails it), the preamble, a PING answered by the far `termbridge accept` (in probe mode: no keys, no core), and a clean end; it prints one `ok`/`FAIL` line per check and exits 0 only when all four pass. `termbridge ls [--json]` (or `status` without a name) lists the live links in the session dir and `termbridge status <name> [--json]` shows one (peer, role, key, pid, streams, uptime), each through the link's own `peers/<name>.ctl` (0600); `termbridge unlink <name>` ends one in order, as SIGTERM to it does. `termbridge peer rm <name>` (or `unpair <name>`), and a pin replaced by `peer add --replace` or `pair --replace`, also end a live link to that name: a link made with the old key does not outlive its pin, even one whose handshake ran while the pin went. Exit codes: 0 an orderly end or a pin written, 1 the link or pairing failed (`Key_Mismatch` names a key that is not the pin), 2 bad arguments.
- `termd bridge-stream <nama>` is what termbridge runs for each inbound stream of peer `<nama>`: stdin/stdout carry that stream, a whole session link starting with HELLO. The stream acts as principal `<nama>`, Remote, under `grants/<nama>.lua`; with no usable grant (none, broken or expired) every request is Forbidden. See [PROTOCOL.md](PROTOCOL.md#bridge-stream-one-inbound-stream-of-a-linked-peer). Exit codes: 0 the stream or the core ended, 1 no HELLO in time or no core, 2 bad name, 5 HELLO refused.
- `term client attach ssh:server <id> [--tty]` shows a session of another machine in a window of
  its own, or with `--tty` in this terminal through `termctl attach` (term installed there,
  a `termctl guest` forced command in its `authorized_keys`); `term client connect ssh:server`
  gives a shell where every `termctl` command reaches it. The ssh helper is `term-adapter-ssh` from
  [term-contrib](https://github.com/dwlhm/term-contrib); see `docs/PROTOCOL.md` ("SSH guest",
  "Remote helpers").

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
   `termctl read reviewer` works wherever `termctl read <id>` did. A second live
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
