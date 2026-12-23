# `term` CLI Reference

`term` is the helper of Term.app, the GUI. It changes the window over
`$TERM_SESSION_DIR/ctl.sock`: it starts Term.app when none runs, and a command
that changes the window brings it to the front (reading it, `view ls` and
`group ls`, does not). Sessions themselves belong to [`termctl`](cli.md):
what you can do to a session in the window, you can do with `termctl`. The
contract is in [`docs/internal/CLI_SURFACE.md`](../internal/CLI_SURFACE.md).

```text
term [options]                                    open a window (or focus the running one)
term <session> <action> …                         a session's pane
term tab | group | view | app …                   tabs, groups, the window
```

The pattern is the same as `termctl`'s: **thing, target, action**.

---

## Targets

| Target | Means |
|---|---|
| `<session>` | a session id or name, as in `termctl`; `.` is this shell's session (`$TERM_SESSION_ID`), or the focused one outside a term session |
| `<t>` (tab) | a tab id or title, or `.` for the active tab |
| `<g>` (group) | a group id or name, or `.` for the active tab's group |

- An id is tried first; a title or name made of digits is reached when no tab
  or group has that id.
- A name two tabs or groups share is refused (exit 2) with both ids; use one.
- Quote a title with spaces: `term tab "build logs" select`.
- A tab titled `new`, a group named `new` or `ls`, and a session named like a
  command below (`tab`, `group`, `view`, `app`, `help`, …) are reached by
  their id. New sessions cannot take those names (`termctl new --name`).

---

## Sessions

A session is shown in at most one pane of the window: attaching a session that
is already shown focuses it.

| Command | Does |
|---|---|
| `term <session> attach` | show the session (a new tab), or focus it when shown; prints its id |
| `term <session> focus` | focus its pane (and its tab) |
| `term <session> zoom` | toggle its pane's zoom |
| `term <session> detach` | close its pane; the program keeps running in the background (`termctl ls`) |
| `term <session> close` | close its pane as the window does (a dialog when it asks) |
| `term <session> swap <session>` | swap the two panes |
| `term <session> split [--dir h\|v] [--ratio r] [--session <s> \| -- cmd…]` | split its pane and show another session there, or a new one; prints its id |

## Tabs

| Command | Does |
|---|---|
| `term tab new [--group <g>] [--session <s> \| -- cmd…]` | a new tab with a session (new one by default); prints its id |
| `term tab <t> select` | make the tab active |
| `term tab <t> close` | close it as the window does (a dialog when it asks) |
| `term tab <t> detach` | close it; its programs keep running in the background |
| `term tab <t> rename <name>` / `rename --auto` | set a title / go back to the automatic one |
| `term tab <t> move <n>` / `move --group <g>` / `ungroup` | reorder, put in a group, take out of its group |

## Groups, view, app

| Command | Does |
|---|---|
| `term group new [--name <n>]` | a new tab group; prints its id |
| `term group ls [--json]` | the groups |
| `term group <g> rename <name>` / `close` | rename / close a group |
| `term view ls [--tree] [--json]` | tabs and the sessions they show (with peer, zoom, focus and program surfaces) |
| `term app reload` | read `config.json5` again |

`term view ls --json` answers one object: `{"view":1,"tabs":[{"id","title","active","group","sessions":[{"session","peer","lost","focused","zoomed","surfaces":[{"id","title"}]}]}]}`. An answer is at most 4 KiB, so a very large window answers `too_large`.

---

## Exit codes

The same as `termctl`'s:

| Code | Meaning |
|---|---|
| `0` | done |
| `1` | no such target, or it failed |
| `2` | bad arguments, an ambiguous name, a refused request, or no Term.app |
| `3` | timed out |
| `4` | the session ended |

The forms of earlier releases (`term attach <s>`, `term pane …`,
`term tab close <id>`, `term group rename <g> …`) are refused with exit 2 and
the new form.

## Examples

```bash
id=$(term tab new -- make test)        # a tab running the tests; its session id
term "$id" zoom                        # look at it full size
term tab . rename "tests"
term "$id" detach                      # close the pane, keep it running
termctl "$id" read --until finish      # wait for it without a window
term "$id" attach                      # show it again
```
