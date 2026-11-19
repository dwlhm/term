# term CLI

`term` runs in three processes: the **holder** owns PTYs and child processes,
the **core** parses every session and serves clients over a unix socket
(`$TERM_SESSION_DIR`, default `/tmp/term-<uid>`), and **viewers** (the window,
the CLI) show or drive sessions. Sessions outlive the window.

The CLI documents itself, so this file only says where to look:

| What | Where |
|---|---|
| Commands | `term --help` |
| One session verb | `term session <verb> --help` |
| Programs (`term run`, `term program`) | [`docs/PROGRAM.md`](PROGRAM.md) |
| Guide for AI agents | `term skill show` (installed by `term skill setup`) |
| The socket protocol (any program can use it) | [`docs/PROTOCOL.md`](PROTOCOL.md) |

Interacting with another session uses non-invasive reading and atomic sending:
- `term session read [id] --tail --prompt` waits reactively for command completion.
- `term session read [id] --last` retrieves clean command output.
- `term session send [id] "command" --key Enter` sends input directly to the PTY.
- `term session tell <id> "task"` asks a session and waits for its answer; a
  worker there takes it with `term session next` and ends it with
  `term session answer <request> "result"` (no worker waiting: rejected, exit 5).
- `term split <right|down> [id]` and `term tab [id]` control GUI window layout.
- `term run <program>` runs a term program (a Lua file returning `term.program{…}`); `term program ls` lists them.
- `term client attach ssh:server <id>` shows a session of another machine (term installed there,
  a `term transport stdio` forced command in its `authorized_keys`); `term client connect ssh:server`
  gives a shell where every term command reaches it. The ssh helper is `term-adapter-ssh` from
  [term-contrib](https://github.com/dwlhm/term-contrib); see `docs/PROTOCOL.md` ("Stdio transport",
  "Remote helpers").

Every program in a session gets `TERM_SESSION_ID=<id>`; `observe` and `read`
default to it; a request it sends comes from it, and `next`, `answer` and
`progress` act on it. Exit codes: 0 ok · 1 error (or a request failed or was
cancelled) · 2 no session core · 3 timed out · 4 the session ended first ·
5 rejected.
