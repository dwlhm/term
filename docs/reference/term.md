# `term` CLI Reference

`term` is the helper of Term.app, the GUI. It changes the window over
`$TERM_SESSION_DIR/ctl.sock`: it starts Term.app when none runs, and a command
that changes the window brings it to the front (reading it, `view ls`,
`group ls`, `popup ls`, and `--no-focus` on `tab new` or `split` do not).
Commands that launch a new program (`tab new`, `split`, `popup new`) check
that Term.app is reachable before spawning anything, and exit 2 pointing to
`termctl new` when the GUI is unavailable. Sessions themselves belong to [`termctl`](cli.md):
what you can do to a session in the window, you can do with `termctl`. The
contract is in [`docs/internal/CLI_SURFACE.md`](../internal/CLI_SURFACE.md).

```text
term [options]                                    open a window (or focus the running one)
term [--peer <name>] <session> <action> …         a session's pane
term tab | popup | group | view | app …           tabs, popups, groups, the window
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
  command below (`tab`, `popup`, `group`, `view`, `app`, `help`, …) are reached by
  their id. New sessions cannot take those names (`termctl new --name`).

---

## A linked machine's sessions: `--peer`

`--peer <name>` (or `$TERM_PEER`), before the session, works as in `termctl`:
the session is looked up, and `-- cmd…` runs, on that linked machine
([remote peers](../guides/remote-peers.md)). Its pane is a tab of this
window like any other; `term view ls` names its peer.

```bash
term --peer box 3 attach                  # session 3 of box, in a tab here
term --peer box tab new -- htop           # runs on box, shown here
term --peer box 3 split --session 4       # beside it, another of box's
```

- It only names where sessions live: `term --peer box view ls` (or `tab <t>
  select`, `group …`, `app …`) is refused, since tabs and groups are this
  window's. `.` with `--peer` is the focused pane.
- Closing or quitting never ends a peer's program: its pane is only let go.
- A peer's tab is titled `box: …` (a title you set stays as you set it).
- Once a session of a peer is shown, the window keeps its link to that peer
  while the link lasts, also after its last tab closes: the peer's other
  sessions are in Background Sessions (⌥⌘A, "peer box"),
  where they can be opened but not killed. The window never looks for peers
  by itself.
- When the link ends (detach, SSH drops), the pane stays, its tab reads
  `box (lost): …`, a banner on the pane says so, and `term view ls` marks it
  lost (`"lost": true`); the peer leaves Background Sessions. It comes back by itself
  when the link returns. What is typed into a lost pane is dropped, and its
  tab cannot be moved to a new window until then.
- No link to that peer: exit 2, as in `termctl`; exit 1 ("no link to peer")
  while the window's own link to it is still lost.
- `swap` and `split --session` take both sessions from one machine.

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
| `term <session> split [--dir h\|v] [--ratio r] [--no-focus] [--session <s> \| -- cmd…]` | split its pane and show another session there, or a new one (keep active tab/focus and window order with `--no-focus`); prints its id |

## Tabs

| Command | Does |
|---|---|
| `term tab new [--group <g>] [--no-focus] [--session <s> \| -- cmd…]` | a new tab with a session (new one by default; keep active tab/focus and window order with `--no-focus`); prints its id |
| `term tab <t> select` | make the tab active |
| `term tab <t> close` | close it as the window does (a dialog when it asks) |
| `term tab <t> detach` | close it; its programs keep running in the background |
| `term tab <t> rename <name>` / `rename --auto` | set a title / go back to the automatic one |
| `term tab <t> move <n>` / `move --group <g>` / `ungroup` | reorder, put in a group, take out of its group |

## Popups

A popup is a session of its own in a floating pane over one tab: any program,
with keyboard, mouse and scrollback as in a pane. It is on screen only while
its tab is; meanwhile its program keeps running.

| Command | Does |
|---|---|
| `term popup new [--title <name>] [--session <s> \| -- cmd…]` | a popup over the active tab with a session (new one by default); prints its id |
| `term popup ls [--json]` | the popups of every tab |
| `term popup close <id>` | close it and end its program, as its `×` does |

- `<id>` is the session's, so `termctl <id> …` and `term <id> focus` work too;
  `term <id> detach` closes the popup and keeps the program running.
- Without `--title` a popup is named after its command, or `Shell`.
- Drag its title to move it and its bottom right corner to resize it. `−` or
  its chip in the top bar puts it away; the chip brings it back.
- It closes when its program exits, and the pane that had the focus gets it back.
- `term tab <t> detach`, or the end of the tab's last pane, leaves its programs
  running in the background.
- It shows this machine's sessions only (no `--peer`).

`term popup ls --json` answers `[{"id","title","tab","minimized","focused"}]`.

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
termctl "$id" wait --until exit        # wait for it without a window
term "$id" attach                      # show it again
```
