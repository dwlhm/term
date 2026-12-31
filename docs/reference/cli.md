# `termctl` CLI Reference

`termctl` is the unified, 100% headless CLI for Term.

```text
termctl [--peer <name>] [--session-dir <dir>] <command | <id|name|.> <action>> …
```

---

## Global Options

Must appear **before** the command or session target:

| Option | Env Variable | Description |
|---|---|---|
| `--peer <name>` | `TERM_PEER` | Route to `$TERM_SESSION_DIR/peers/<name>.sock` instead of local `core.sock`. Never auto-spawns a core. |
| `--session-dir <dir>` | `TERM_SESSION_DIR` | Override socket directory (default: `$XDG_STATE_HOME/term` or `~/.local/state/term`, fallback `$TMPDIR/term-<uid>`). At most 87 bytes on macOS: the dir, `/` and the 15-byte holder socket name must fit `sun_path`. |

---

## Global Commands

These 11 verbs are reserved and cannot be used as `--name` for a session (nor can the first words of the GUI's [`term`](term.md) CLI: `app`, `view`, `group`, `tab`, `popup`, `help`, `client`, `attach`, `pane`):

| Command | Summary |
|---|---|
| `new` | Start a detached session and print its ID (`-a`/`--attach` for interactive TTY) |
| `ls` | List live sessions (default), `--peer`, `--grant`, `--program`, or `--all` (`--json`) |
| `status` | Show local daemon status, wire version, socket path, and counts (never auto-spawns) |
| `whoami` | Print current session ID from `$TERM_SESSION_ID` |
| `peer` | Manage pinned X25519 peers (`id`, `add`, `revoke`, `rm`, `ls`) |
| `grant` | Manage authorization contracts and audit log (`ls`, `allow`, `revoke`, `check`, `log`) |
| `daemon` | Owner-only daemon control (`stop --all`, `kick <client-id>`) |
| `program` | List, run, or validate `term.define{…}` Lua programs (`ls`, `run`, `check`) |
| `docs` | Print offline docs (`session`, `peer`, `grant`, `daemon`, `program`, `define`, `osc`) or manage agent skill install |
| `help` | Show usage overview or detailed help for any command/action |
| `kill` | `kill --exited` removes every exited session and prints each removed ID (one session: `termctl <id> kill`) |

### `termctl new` Options

```text
termctl new [-a | --attach] [--name <name>] [-d <dir>] [-s <COLSxROWS>]
            [-e K=V]… [--clean-env] [--contract <file.lua>] [--as <name>]
            [-- <cmd…>]
```

- Without `-- <cmd>`, launches `$SHELL -l`.
- `--clean-env` passes only user, locale, `PATH`, and Term variables (plus `-e`).
- `--contract <file.lua>` confines the session and all child sessions monotonically using the file's `allow` block.

---

## Per-Session Actions

Syntax: `termctl <id|name|.> <action> [args…]`

- `<id>`: numeric session ID.
- `<name>`: unique name set via `termctl new --name`.
- `.`: resolves to `$TERM_SESSION_ID` of the current session.

| Action | Summary |
|---|---|
| `attach` | Attach interactive TTY to the session. Detach with **`Enter` then `~.`**. |
| `read` | Non-destructive screen/block reader (`--last`, `-n`, `--block`, `--since`, `--clean`, `--elements`, `--tail`, `-t`, `--output text\|json`). |
| `wait` | Wait until the session leaves a state or a condition holds (`--while`, `--until`, `--since`, `-t`, `--json`). |
| `send` | Send text, keys (`--key Enter`), or bracketed paste atomically into the PTY. `--mark` prints a mark of this input for `wait --since`. |
| `mouse` | Send encoded mouse `click` or `scroll` at 1-based `<col> <row>`. |
| `snapshot` | Capture structured screen, terminal modes, and UI elements. |
| `lease` | Hold an exclusive input lease in the foreground (`--pass`, `--json`). |
| `cancel` | Send `SIGINT` and wait for the shell prompt to return. |
| `signal` | Send a POSIX signal to the foreground process group (`INT`, `TERM`, `HUP`, `KILL`, …). |
| `resize` | Resize session PTY dimensions (`2x1`..`1000x500`). |
| `kill` | Terminate the session cleanly. |

### `wait`

```bash
m=$(termctl work send "make test" --key Enter --mark)
termctl work wait --while running --since "$m" -t 10m   # prints the state it is in now
termctl work read --block last --since "$m"             # the output of that command
```

- `--while <state>` ends when the session is in any other state than `running`, `blocked`, `idle` or `prompt`, and prints that state.
- `--since <mark>` ignores a state the session was already in before that input, and still sees a command or turn that ended before the wait began. Without it, a wait right after `send` can end on the old state.
- The exit code is 0 when a condition held, 1 when the mark is newer than the session (its core restarted), 3 on timeout, 4 when the session ended first. `--until finish` exits with the command's exit code.
- `--json` prints `session`, `reached`, `state`, `exit` and `finish`.

`--until` takes a condition. Both options can be repeated in a single call (it returns when any condition matches):
- `prompt` — shell prompt detected (OSC 133)
- `running` — command started running
- `finish` — command finished
- `idle` — program/agent reported idle (OSC 7501)
- `blocked` — program/agent reported blocked, e.g. permission prompt (OSC 7501)
- `exit` — session exited
- `idle:<dur>` — no output for duration `<dur>` (e.g. `idle:5s`)
- `text:<regex>` — visible screen matches regex

---

## Exit Codes

| Code | Meaning |
|---|---|
| `0` | Success (or cleanly detached) |
| `1` | General error, unknown session name, or request failed/cancelled |
| `2` | Invalid arguments, missing TTY, or no session core / missing peer socket |
| `3` | Timed out (`-t` / `--timeout`) |
| `4` | Target session ended before completion |
| `5` | Rejected by core (`Forbidden`, `Busy`, `Unsupported`) |

---

## Files & Paths

| Path | Permissions | Purpose |
|---|---|---|
| `$TERM_SESSION_DIR/core.sock` | `0700` dir | Local session core Unix socket (default dir: `/tmp/term-<uid>`) |
| `$TERM_SESSION_DIR/peers/<name>.sock` | `0600` | Active auto-bridge socket for peer `<name>` |
| `$XDG_CONFIG_HOME/term/bridge/identity.key` | `0600` | Node static X25519 private key |
| `$XDG_CONFIG_HOME/term/bridge/peers/<name>.pub` | `0600` | Pinned X25519 public key for peer `<name>` |
| `$XDG_CONFIG_HOME/term/grants/<name>.lua` | `0600` | Active authorization contract for principal `<name>` |

For per-verb flags and examples, run `termctl help <verb|action>`.
