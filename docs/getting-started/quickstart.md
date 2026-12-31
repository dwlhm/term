# Quickstart

This walkthrough covers the core `termctl` workflow in under five minutes. Everything works from any terminal emulator or SSH session—`Term.app` is not required.

## 1. Start a Session

Create a detached session with a memorable name:

```bash
termctl new --name work -- bash
```

`termctl` prints the numeric session ID and automatically starts the local daemon (`term-core` + `term-holder`) if one is not already running.

> You can also create and attach immediately in one step: `termctl new -a --name work -- bash`.

## 2. Attach and Detach

Attach your current terminal to the session:

```bash
termctl work attach
```

Inside the attached session:
- Detach cleanly without stopping the session: press **`Enter`**, then type **`~.`**.
- Type a literal `~` at the start of a line: type **`~~`**.

## 3. List Sessions and Check Daemon Status

```bash
termctl ls
termctl status
```

`termctl ls` displays each session's ID, `STATE` (`running`, `prompt`, `idle`, `blocked`, `exit`), `NAME`, foreground `APP`, and status message (`MSG` via OSC 7501).

## 4. Drive and Read Sessions Non-Destructively

You can send commands and wait for completion without polling or scraping raw PTY bytes:

```bash
# Send input atomically; the mark names this input
m=$(termctl work send "echo hello && sleep 1 && uname -s" --key Enter --mark)

# Block until the command finishes
termctl work wait --until finish --since "$m" -t 30s

# Retrieve only the last command's clean output
termctl work read --last
```

Common `--until` conditions (repeatable in one call):
- `prompt` — shell returned to prompt (OSC 133)
- `finish` — current command completed
- `idle` / `blocked` — interactive program/agent reported status (OSC 7501)
- `idle:5s` — screen has been quiet for 5 seconds
- `text:<regex>` — screen matches a regular expression
- `exit` — session process exited

## 5. Clean Up

Stop a single session:

```bash
termctl work kill
```

Or shut down the local daemon and all sessions in the current session directory:

```bash
termctl daemon stop --all
```

---

## Next Steps

- [Linux Server Deployment](../guides/server.md) — Run persistent sessions on remote servers.
- [Remote Peers & SSH Auto-Bridge](../guides/remote-peers.md) — Control server sessions transparently via `termctl --peer <name>`.
- [`termctl` CLI Reference](../reference/cli.md) — Full list of commands, flags, and exit codes.
