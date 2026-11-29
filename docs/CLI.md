# term CLI

`term` runs in three processes: the **holder** owns PTYs and child processes,
the **core** parses every session and serves clients over a unix socket
(`$TERM_SESSION_DIR`, default `/tmp/term-<uid>`), and **viewers** (the window,
the CLI) show or drive sessions. Sessions outlive the window.

The CLI documents itself, so this file only says where to look:

| What | Where |
|---|---|
| Commands (`termctl`, `termd`, `term`) | `termctl --help` · `termd --help` · `term --help` |
| One client verb | `termctl <verb> --help` |
| Programs (`termctl run`, `termctl program`) | [`docs/PROGRAM.md`](PROGRAM.md) |
| Guide for AI agents | `termctl skill show` (installed by `termctl skill setup`) |
| The socket protocol (any program can use it) | [`docs/PROTOCOL.md`](PROTOCOL.md) |

Interacting with another session uses non-invasive reading and atomic sending:
- `termctl read [id] --until finish` waits reactively for the next command finish (repeatable `--until`: `prompt`, `running`, `blocked`, `finish`, `exit`, `idle:<dur>`, `text:<regex>`).
- `termctl read [id] --last` retrieves clean command output.
- `termctl send [id] "command" --key Enter` sends input directly to the PTY.
- `termctl mouse [id] click|scroll <col> <row> [--button left|middle|right] [--up|--down]` sends mouse input when the program enables mouse reporting (exits 5 otherwise).
- `termctl lease [id] [--pass] [--json]` holds an exclusive input lease in the foreground, streaming lease events until SIGINT/SIGTERM or stdin EOF (releases with flush).
- `termctl tell <id> "task"` asks a session and waits for its answer; a
  worker there takes it with `termctl next` and ends it with
  `termctl answer <request> "result"` (no worker waiting: rejected, exit 5).
- `term split <right|down> [id]` and `term tab [id]` control GUI window layout.
- `termctl run <program>` runs a term program (a Lua file returning `term.program{…}`); `termctl program ls` lists them.
- `termd status`, `termd grant ls`, `termd kick <client>`, and `termd stop --all` manage the local daemon and clients.
- Named grants live in the owner's config dir (`$XDG_CONFIG_HOME/term/grants`, default `~/.config/term/grants`) as Lua `term.contract{}` files (dir 0700, file 0600): `termd grant allow <nama> [--class k] [--for d | --always] [--replace]` asks the OS to authenticate before writing, `termd grant check [--json] [file.lua]...` evaluates them, and `termd grant remove <nama>` deletes one without auth. `termd grant ls [--json]` shows both connected clients and these files. Without flags `allow` grants `observe:sessions=any` for 24h; `--always` omits the deadline.
- `term client attach ssh:server <id>` shows a session of another machine (term installed there,
  a `term transport stdio` forced command in its `authorized_keys`); `term client connect ssh:server`
  gives a shell where every `termctl` command reaches it. The ssh helper is `term-adapter-ssh` from
  [term-contrib](https://github.com/dwlhm/term-contrib); see `docs/PROTOCOL.md` ("Stdio transport",
  "Remote helpers").

Every program in a session gets `TERM_SESSION_ID=<id>`; `observe` and `read`
default to it; a request it sends comes from it, and `next`, `answer` and
`progress` act on it. Exit codes: 0 ok · 1 error (or a request failed or was
cancelled) · 2 no session core · 3 timed out · 4 the session ended first ·
5 rejected.
