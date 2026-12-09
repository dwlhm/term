# Term session protocol

Every `termctl` verb is a thin client of one unix socket. Any program can
speak it directly, without spawning the CLI: an app that answers requests for
an endpoint, a forked tool that asks a session for something, a daemon.

## Connecting

| | |
|---|---|
| Socket | `$TERM_SESSION_DIR/core.sock`, default `$TMPDIR/term-<uid>/core.sock` (`/tmp` when `TMPDIR` is unset) |
| Lock file | `$TERM_SESSION_DIR/core.sock.lock` (mode 0600, `flock` held by the active core so concurrent auto-spawns yield at most one core) |
| Who may connect | the same uid only (the core checks the peer) |
| Your own session | `$TERM_SESSION_ID` (set in every program a session runs) |

The core runs while a window or a session exists. `termctl new …`
starts it when nothing runs.

## Framing and encoding

Wire version **0.16.0** (the session link; the core ↔ holder link stays 0.0.2).
A frame is `[kind u8][channel u32][length u32][payload]`, 9-byte header, at
most 1 MiB of payload. Requests and answers use channel 0. Every integer is
little-endian. `bool` is one byte (0 or 1). `str` is a `u32` byte length
followed by UTF-8 bytes, without a terminator; `bytes` is the same with any
bytes (u32 length, then them). Enums are `u8`.

Kinds 0 `DATA`, 1 `CREDIT` and 2 `CLOSE` belong to channels (see attaches);
kind 255 carries a file descriptor: its payload is `[kind u8]` + body and the
fd comes with its first byte (SCM_RIGHTS on the unix socket; the n-th kind
255 frame owns the n-th fd received). Only a connection whose HELLO role is
viewer (3) is granted `IMAGE_SHM`, the one cap that sends fds; any other
gets image pixels in frames, so its bytes can be carried over a pipe.

**Every channel 0 frame after HELLO starts with `u32 req`**, in both
directions. You pick a new non-zero `req` per request; every answer to it
carries the same `req`, so answers never mix, whatever else is in flight on
the connection. `req` 0 is a notice (`EVENT`, `REMOVED`, `LEASE_EVENT`). The
payloads below are what follows `req`.

### Handshake

Send `HELLO` (10), and read the core's `HELLO` before anything else. HELLO has
no `req`:

| field | type | value |
|---|---|---|
| version | u32 | `0x001000` (major<<16 · minor<<8 · patch = 0.16.0) |
| role | u8 | 4 (a client: `Cli`); 5 `Derived` is a tier the core started (history), which does not keep an idle core alive |
| caps | u64 | 0 |
| build | str | anything (informational) |

Before 1.0 major and minor must match the core's; patch may differ. A refusal
is the core's `HELLO`, then `FAIL` with `req` 0, then the core closes: code 6
(`Version`, the reason names both versions), 5 (`Busy`: every connection slot
is taken; one of the 16 is kept for a window, role 3 `Viewer`) or 3 (a role
that may not connect). A connection that sends no HELLO within 2 s is closed,
and one that then sends nothing for 60 s is dropped: a client that only
listens or waits for a long answer sends a keepalive at least every 20 s, an
empty `CREDIT` (1) on channel 0 (four zero bytes), which means nothing else.

### Answers you may get to any request

| kind | payload (after `u32 req`) |
|---|---|
| `OK` (85) | empty, unless the request says otherwise |
| `FAIL` (84) | u8 code · str reason |
| `EVENT` (83), `req` 0 | a session row that changed (sent to every client: skip it, or follow rows) |
| `FINISH` (89), `req` 0 | u32 id · u32 seq · bool has_code · i32 exit_code · u8 status (1 ok, 2 error): one event per `running\|blocked → prompt` transition |
| `BLOCK` (120), `req` 0 | u32 session_id · u32 block_id · u8 kind (1 complete, 2 partial, 3 clear, 4 gap) · u8 source (0 none, 1 osc133, 2 pgrp, 3 unstructured) · str command · bool has_exit_code · i32 exit_code · u8 status (1 ok, 2 error) · str cwd · i64 started_ns · i64 ended_ns · bool alt · bool cont_head · bool cont_tail · u32 n_lines · n_lines * str lines. Delivered only to clients that subscribed with `BLOCK_SUB`. A logical line longer than the block budget (<= 64 KiB) is split: a partial with `cont_tail` ends in an open line, and the next event of that block starts with `cont_head` and continues it (an event with no lines closes it; a clear drops it). When a subscriber's queue is full, skipped blocks are reported via a gap event carrying the missing block_id once space is available |
| `REMOVED` (86), `req` 0 | u32 id: that session is gone |

Each request gets exactly one final answer: its answer kind or `FAIL`. Some
get progress answers before it (`TELL`, `RESULT`). The core answers by itself
a request with `req` 0, a `req` still open, an unknown kind or a body that does
not decode (`FAIL` 3), and the 33rd request open at once (`FAIL` 5).

FAIL codes: 1 Not_Found · 2 Exited (a request ended) · 3 Bad_Request ·
4 Spawn_Failed · 5 Busy · 7 Timeout · 8 Unsupported (the program did not
ask for that input: mouse reports, a key it has no encoding for) ·
9 Forbidden (the client's grant does not allow it) · 10 Name_Taken (`CREATE`
with the name of a live session). 6 is the handshake's alone.

**Grants.** A client of the same uid on the local socket may do everything.
`NARROW` (116: a contract · str principal (may be empty) · bool remote) answers `OK` and
leaves the connection only that, for good. The contract is u8 n · n × str
guest · bool spawn omitted, and if not omitted: bool max present · u32 max ·
expiry; then five session entries in the order observe, act, kill, shape,
message, each bool omitted, and if not omitted: sessions as bool any · bool
own · u32 n targets (≤ 64) · n × (u32 id · str name) · u32 n owned targets
(≤ 64) · n × (u32 id · str name) · expiry. A session is allowed when any, or
own and the target is owned, or it is in targets, or it is in owned targets
and owned. The zero sessions field (`any` and `own` false, both lists empty)
allows nothing. An expiry is u8 use limit (0 missing · 1 once · 2 instance · 3
unlimited) · i64 duration in ns (0 = none, never negative) · bool local only.
A duration counts from the moment the core accepts the NARROW, so a later
NARROW is checked against what is left of the first. The core keeps the
contract only when it is within what the connection has left (nothing in it
grants more than the old one: omitted entries, session lists, use limits,
durations, guests and local-only each only shrink); a NARROW that would widen anything fails 9. A principal names
who the connection acts as from then on (what it creates is that
principal's): only a connection that still has the local grant may name one,
so it is named once; it is ≤ 64 bytes of text without control characters
and never `local` (else 3). A transport names it before handing the
connection to an adapter (see Transports). `remote=true` marks an inbound
bridge: it turns a Local connection Remote for good (one way only — a later
`remote=false` fails 9; so does `remote=true` from a connection that has
registered a guest still alive, which would stay Local), and an expiry with
local only never grants anything to that connection. Every request is then checked: CREATE needs
create; reading a session (ATTACH, READ, OBSERVE, WATCH, SNAPSHOT, SETTLE,
ELEMENTS) needs it in scope; SEND, SIGNAL, ACT, SESSION_SIZE, LEASE, TELL,
NEXT, UNLISTEN, ANSWER and PROGRESS need control as well; KILL needs a session of the
client's own principal; SHUTDOWN needs the local transport. CANCEL needs the
request's sender (its principal) or control of its session; RESULT needs its
sender. An observe client's attach only
watches, `LIST` and row events show only sessions in scope. A grant is
checked again on every use, not once: an attach whose grant no longer covers
its session (after a NARROW, a revoke, or once it expired) is closed with the
reason `the grant no longer covers this session` (CREATE's own attach is
checked as the create it was), and a WATCH, SETTLE, queue claim or queue wait
answered after that fails 9.

**Guests of a process tree.** `GUEST_START` (124: u32 pid · i64 start ns ·
str name · a contract as in NARROW · u8 auth) answers `GUEST_STARTED` (81: u32 guest
id). `auth` is the CLI's claim (0 none · 1 Touch ID · 2 password), copied to
the `guest` audit line as `"auth":"touchid"|"password"|"none"`; the core does
not verify it. It registers one process instance, its pid and its start time (a reused
pid is another instance), as a guest: a connection whose process is that
instance or below it (a descendant, found by walking parent pids) joins with
the guest's contract and acts as `name` (the rules of NARROW's principal,
never empty), whatever else it asks for; it is Remote when the connection
that registered the guest was. Uses are the guest's: every connection that
joins through it spends from the same spawn max and use limit. Fails 3 when no live process has
that pid and start time (or the name is unusable), 9 when the sender is
neither that process nor an ancestor of it, 5 when the core keeps its 32
guests already. Like NARROW it needs no class, since it can only narrow: a
sender with the local grant gets the contract it asks for; any other sender
(a guest inside a guest) gets the intersection of what it has left and what it
asks for, so a nested guest is within its parent, and names it as itself or
as a name its contract's guest list holds (else 9: another principal's name
would let an own-scope grant reach that principal's sessions). A guest whose process ended
is dropped when the core next meets it. The nearest registered ancestor
decides. Limits: a process that leaves the tree (reparented to init) is
outside it, and a connection whose peer pid the transport cannot tell keeps
the local grant (one whose process is already gone when the core meets it,
so its tree cannot be told, gets nothing while any guest is registered); this is a guard against accidents and an audit trail
(`grant log` shows `guest` with the pid), not a boundary against a hostile
process of the same uid. Guests, and each session's owner and name, outlive a
core restart: the core keeps them in `grants.state` in the session dir
(0600) and reads it back before it serves anyone; a guest whose process is
gone is dropped then. A file it cannot read is moved to `grants.state.bad`,
audited as `state_lost`, and the core starts with no guests.

**Clients** (local transport only, else 9). `CLIENTS` (117) answers
`CLIENTS_RESULT` (99): u32 n, then per client u32 id · u8 role · bool
control · bool local · str principal · u32 idle seconds · u32 n · n × (u32
session · bool observe · bool frames) · bool remote. `CLIENT_KICK` (118, u32 client)
drops it; `CLIENT_DETACH` (119, u32 client · u32 session, 0 = all) ends its
attaches and leaves it connected. `CLIENT_REVOKE` (123, u32 client)
revokes its grant at once and closes its attaches while leaving the connection open.
All answer `OK` or 1 Not_Found.

## Sessions

`LIST` (60) answers `SESSIONS` (80): u32 count, then one row per session. A row is:
`u32 id · u8 state (1 Prompt, 2 Running, 3 Blocked, 4 Exit, 5 Idle) · u8 source (1 Pgrp, 2 Osc133, 3 Osc7501, 4 Exit) · bool suspect · bool active · bool attached · u32 pid · u32 elapsed_s · u32 quiet_s · i32 exit_code · u16 cols · u16 rows · u32 cmd_seq · i32 last_cmd_exit · bool has_cmd_exit · u32 finish_seq · u8 finish_status (0 none, 1 ok, 2 error) · bool has_finish_code · i32 finish_code · str name · str process · str command · str cwd · str title · str status (OSC 7501 msg) · str controller (the lease owner) · bool controller_pass · u32 queue_pending · u32 queue_claimed · str app (OSC 7501) · str kind (OSC 7501)`

### Session verbs

Each body starts with the u32 session id. A size is u16 cols · u16 rows ·
u16 xpixel · u16 ypixel. A prompt state is u8 0 None, 1 Prompt, 2 Input, 3
Executing.

| request | body after the id | answer |
|---|---|---|
| `KILL` (62) | — | `OK` |
| `SHUTDOWN` (64) | no id, empty: end the core and every session | `OK` |
| `READ` (66) | u32 history lines · bool last (only the last command's output) | `TEXT` (87): the plain text, the rest of the body |
| `OBSERVE` (65) | u32 history lines | `OBSERVE_RESULT` (88): a session row · u16 cols · u16 rows · bool alt screen · u8 prompt state · bool has exit · i32 exit code · u32 cmd_seq · str text |
| `SEND` (67) | the rest of the body: bytes for the program, as typed | `OK` |
| `SESSION_SIGNAL` (68) | i32 signal, to the foreground process group | `OK` |
| `SESSION_SIZE` (69) | a size; only while no attach owns the size | `OK` |
| `WATCH` (77) | u8 events (bit 0 prompt, 1 executing, 2 exit) · u32 timeout ms · bool has since · u32 since (a prompt with cmd_seq > since answers at once) | `WATCH_RESULT` (90): u32 id · u8 event (0, 1, 2) · i32 exit code · u8 prompt state · u32 cmd_seq; FAIL 7 when the time is up |
| `BLOCK_SUB` (78) | bool enable (subscribe or unsubscribe this client to command blocks for session id) | `OK` |
| `ELEMENTS` (110) | — | `ELEMENTS_RESULT` (97): u32 n, then per element u32 ref · u8 role (0 panel, 1 dialog, 2 button, 3 checkbox, 4 radio, 5 input, 6 listitem, 7 tab, 8 scrollbar, 9 statusbar, 10 link, 11 prompt, 12 output) · u16 row · u16 col · u16 width · u16 height · u8 state (1 focused, 2 selected, 4 checked) · str name · str text |
| `PAIR_START` (125) | str name (≤ 64 bytes, a named grant) | `PAIR_RESULT` (128), later; `FAIL` 1 / 2 / 3 / 5 / 9 |
| `PAIR_CONFIRM` (127) | bool ok · 6 raw digit bytes (the code the owner was shown) | `PAIR_RESULT` (128); `FAIL` 3 / 5 / 7 / 9 |

`PAIR_CODE` (126) is a notice to the requester: u32 session · str name ·
6 raw digit bytes. The core writes its temporary X25519 public key into that
session's PTY as `OSC 8401 ; pair ; <base64 32 bytes> ST`, waits for the
peer's key on the same channel, then sends this notice. `PAIR_RESULT` (128)
is u32 session · str name · bool ok · 32 remote public bytes · 32 local public
bytes · 32 local private bytes (all zero when ok is false). Only the local
owner may start or confirm a pairing; one session holds at most one pairing
for 120 seconds. A timed-out or rejected pairing clears the keys; no secret
ever appears in the PTY. A second guest key during one pairing aborts it, and
CONFIRM succeeds only when its code equals the current one (compared in
constant time); otherwise no keys are returned.

### Reactive Command Tracking
Each session tracks command execution sequence and completion:
- `cmd_seq`: Monotonically incrementing command sequence number (from OSC 133 prompt markers).
- `has_cmd_exit`: True when the previous command has finished with an exit status
  (its `D` carried one; a `D` without one clears it).
- `last_cmd_exit`: The exit status of the previous command (`err=` takes precedence).

The markers are OSC 133 (semantic prompts with kitty's options) and VS Code's
OSC 633 `A`/`B`/`C`/`D`, which mean the same. A row's and a block's `command`
is the line the shell reported (`133;C;cmdline_url=` or `cmdline=`, `633;E`)
when it reported one, otherwise the text between `133;B` and `C` on the
screen; control characters never reach it. `633;P;Cwd=<path>` sets `cwd` as
OSC 7 does. Term sets no `VSCODE_NONCE`, so a 633 nonce is not checked: the
command line is only shown, never run, and the cwd is trusted as OSC 7's is.

`CREATE` (61: str name · u32 argc · argc × str · u32 envc · envc × str
"K=V" · str cwd · size, then u64 caps · u64 budget min · u64 budget max ·
u32 model · u32 notify) and `ATTACH` (63: u32 session · size · bool observe · u64 caps ·
u64 budget min · u64 budget max · u32 model) answer `ATTACHED` (82): u32
session · u32 channel · u64 granted caps · u32 core model. `model` is the
state_sync model version (major<<16 · minor<<8 · patch; this core serves
0.3.0 = `0x000300`); a state-sync attach
whose model the core cannot serve (before 1.0: another major or minor) fails
with 8 and a reason naming both versions. The core is the only parser: an attach never gets PTY bytes to
parse and never types bytes. Caps (state_sync `Cap` bits) pick what it gets:

`notify` is the session whose input receives one safety-net line when the
created session exits (`[term] session <id> <name> exited <code>`) or first
enters `blocked` (`[term] session <id> <name> is blocked`), each followed by
Enter. 0 sends nothing; a target that is gone or has exited is silently
dropped, and a session never notifies itself. A CREATE with notify requires
`act` on the target, checked with the caller's contract at creation time;
otherwise the CREATE fails 9. The program's normal reports still go through
`SEND` by the application itself.

The program's environment is the holder's (frozen when the holder starts), minus other terminals' identities and coding-agent session markers (`CLAUDECODE`, `CLAUDE_CODE_SESSION_ID`, `CODEX_THREAD_ID`, `AI_AGENT`, …; `src/platform/pty/pty_env.odin`), then Term's own (`TERM`, `TERM_PROGRAM`, …), then CREATE's `K=V` entries (a later entry replaces an earlier one with the same key; `TERM_SESSION_ID` is set last). The entry `TERM_SESSION_ENV=clean` is a request, not a variable: the holder removes it and passes on only `HOME USER LOGNAME SHELL PATH TMPDIR TZ LANG LANGUAGE LC_* XDG_* SSH_AUTH_SOCK __CF_USER_TEXT_ENCODING` and `TERM_SESSION_DIR TERM_CTL_SOCK TERM_SESSION_OWNED` of its own environment. It travels as an entry because the spawn body reaches holders byte for byte; an older holder sets it as a plain variable.

- **State sync** (bit 0 `STATE_SYNC`, with 1 `SEMANTIC_INPUT`, 2 `IMAGES`,
  3 `SURFACES`, 4 `HISTORY`, 6 `IMAGE_SHM`): `DATA` (0) carries
  u32-length-prefixed frames (see "State sync frames"); you acknowledge each with `V_FRAME_ACK` (111)
  and send input as `V_EVENT` (112), one semantic input the core encodes for
  the program's modes and sanitizes (a raw input keeps only what a person
  could type). `V_HISTORY_REQ` (113) and `V_IMAGE_REQ` (114) fetch history and
  image pixels; with `IMAGE_SHM` the pixels come as `V_IMAGE_FD` (115), an fd
  message (kind 255, see Framing) of u64 hash · u32 size with a read-only shm
  fd, else in frames.
- **Raw stream** (bit 5 `RAW_STREAM` alone): read-only (always observe);
  `DATA` is the program's output as it came, for recorders that parse it
  themselves. A reader that falls behind has the stream closed (no repaint).
- **None**: `ATTACH` fails (8 Unsupported); `CREATE` only creates the session
  (channel 0), for someone else to attach (`termctl new`).

Everything on an attach channel is a frame of that channel with no `req`:
the payload is exactly what is written here (`V_FRAME_ACK` is the bare u64).
`DATA` is limited by credit: a channel starts with 256 KiB, and you send
`CREDIT` (1, u32 bytes) on it for what you consumed. The session's size is
the size of its most recently active controlling attach: the size in
`ATTACH`, then `V_RESIZE` (71, a size with pixels) when yours changes.
The colours a program reads (OSC 4, 10, 11, 12 queries; `CSI ? 996 n` and
mode 2031) are the ones the user sees where it set none: tell the core yours
with `V_THEME` (129: 3 × u8 default fg · 3 × u8 default bg · 3 × u8 cursor ·
16 × 3 × u8 ANSI colours 0–15; 16–255 follow xterm's cube and grey ramp;
fields after these are skipped) right after `ATTACHED` and again when they
change. The session's program sees the theme of the attach that owns its size;
when that attach sent none, or none controls the session, the core answers
Term's default theme (Catppuccin Mocha: fg `#cdd6f4`, bg `#1e1e2e`, cursor
`#89b4fa`, `packages/ui` `TERMINAL_THEME_DEFAULT`). A change the program sees is
a palette update: one that set `?2031` gets `CSI ? 997 ; 1|2 n` (dark|light,
from the background: dark below CIE L* 50). `V_THEME` has no answer; an older
core ignores it.
Detaching is `CLOSE` (2) on the channel (no answer). When the session's
program ends, the frames still queued arrive, then the core closes the
channel the same way; the session stays listed as exited until it is killed
(then `REMOVED`).

The budget (bytes, min ≤ max; max 0 = the default 256 KiB … 1 MiB) is how much
history the core backfills into your frames after the screen.

### State sync frames

On an attach channel, `DATA` bytes are a stream of messages, each a u32
length then that many bytes; a message is one frame. A frame is a list of
records, each `[kind u8][u32 length][body]`; skip a record whose kind you do
not know (a newer core). In order:

| record | body |
|---|---|
| 1 `BEGIN` | u64 seq · u64 base_seq · u32 epoch |
| 2 `STYLE`* | u16 id · color fg · color bg · color underline · u8 underline (0 none, 1 single, 2 double, 3 curly, 4 dotted, 5 dashed) · u8 flags (bit 0 bold, 1 dim, 2 italic, 3 underline, 4 inverse, 5 strike, 6 blink, 7 hidden) · u8 decorations (bit 0 overline, SGR 53). Decorations is a tail field: an older core leaves it out (none), and you skip fields after the ones you know |
| 3 `LINK`* | u16 id · str uri (the core allows only safe schemes) |
| 4 `VIEW`* | u16 grid (0 = the main screen) · i64 top_line · i64 history_count · u16 rows · u16 cols · u32 n · n × row |
| 5 `CURSOR` | u16 grid · u16 row · u16 col (0-based on that grid's visible rows, whichever frame its `VIEW` came in) · u8 shape (0 block, 1 beam, 2 underline) · bool blink · bool visible |
| 6 `HINTS`? | bool mouse captured (clicks are the program's, not a selection) · bool alt screen (a wheel without mouse capture means arrow keys; the frames already show the right screen) · bool sync output (?2026 held: keep showing what you show) · str pointer shape · 3 × u8 default fg (OSC 10) · 3 × u8 default bg (OSC 11) · u8 lines per wheel step (0 = yours) · bool app cursor · u8 kitty keyboard flags · u8 mouse mode (0 none, 1 ?9, 2 ?1000, 3 ?1002, 4 ?1003) · u8 mouse format (0 X10, 1 SGR, 2 SGR pixels, 3 UTF-8 ?1005, 4 urxvt ?1015) · bool bracketed paste · bool focus reports · u16 focused grid · u8 modifyOtherKeys (0–2) · u8 colours set (bit 0 fg, 1 bg, 2 cursor; an unset one is yours, its bytes mean nothing) · 3 × u8 cursor colour (OSC 12) · bool reverse video (DECSCNM ?5: draw the screen with the default fg and bg swapped) · bool application keypad (DECKPAM, ESC =: an unmodified keypad key sends SS3, xterm ctlseqs VT220 keypad) · u16 n · n × (u8 index · 3 × u8 rgb): the palette entries the program set (OSC 4; every set entry each time, an entry not listed is yours). u8 progress state · u8 progress value: OSC 9;4 (ConEmu; 0 none, 1 normal, 2 error, 3 indeterminate, 4 paused; value 0–100; an unknown state reads as none). Fields after focused grid are tail fields: an older core leaves them out (nothing set), and you skip fields after the ones you know. Absent: unchanged |
| 7 `GRID`* | u8 op (0 create, 1 update, 2 destroy) · u16 id · u8 kind (0 split, 1 popup) · u16 parent · u8 dir · u8 ratio · i32 z · u8 anchor · 4 × i32 rect · u8 chrome · bool visible · str title · u32 image · u8 fit: an OSC 8400 surface (this core sends them to every state-sync attach and grants `SURFACES`) |
| 8 `IMAGE`* | u32 id · u32 width · u32 height · u64 hash · u8 anim · u32 loops · u32 current · u32 n · n × (u32 delay ms · u32 x · u32 y · u32 width · u32 height · u8 composition · u8 channels · u64 pixel hash · u32 size) (cap `IMAGES`; pixels by `V_IMAGE_REQ`) |
| 9 `PLACE`* | u32 id · u32 image · u16 grid · i64 line · u16 col · u16 cols · u16 rows · i32 z · 4 × u32 source rect · u16 cell_x_offset · u16 cell_y_offset (kitty X/Y pixel offset inside the first cell). `cell_x_offset` and `cell_y_offset` are tail fields: an older core leaves them out (0), and you skip fields after the ones you know |
| 10 `UNPLACE`*, 12 `UNDEFINE`* | u32 id: a placement, an image gone |
| 11 `EVENT`* | u16 kind, then: 1 title (str) · 2 notify (str title · str body) · 3 clipboard (u8 target · bytes) · 4 bell; skip kinds you do not know |

A color is u8 kind (0 default, 1 palette, 2 rgb) · u8 index · 3 × u8 rgb. A
row is i64 line · u64 gen · u8 flags (bit 0 wrapped into the next line, 1 a
prompt) · u32 n · n × run, and a run is u16 style · u16 link (0 none) · u16
cells · str text (UTF-8, every cell of the run: a blank is a space, a wide
character is 2 cells, a cluster is its whole text; a row ends at its last
cell with content, the rest is blank in the default style). Style and link
ids are defined once per epoch, before the first row that uses them, and
hold until the next epoch; style ids start at 1 (the default look has one
too), link 0 is none.

**Applying a frame.** Rows are addressed by `line`, which never changes while
the epoch lasts: a grid shows lines [top_line, top_line + rows), and what is
above top_line is history. A frame with `base_seq` 0 or an `epoch` other than
the last one replaces everything you hold (resize reflow, alt screen, a
cleared history). Any other frame starts from the frame you applied last
(`base_seq` = its seq). For each `VIEW`: move the window to the new top_line
and rows (rows that leave the top become history; rows below a smaller
screen go), then put each changed row at its line (a line above top_line is
backfilled history). Rows not sent did not change. Then send `V_FRAME_ACK`
(111, u64 seq) and `CREDIT` for the bytes: the core keeps at most one frame
unacknowledged in flight, and a frame you missed (dropped behind a full
backlog) is followed by a new epoch, never by a gap. Ask for older history
with `V_HISTORY_REQ` (113, i64 from · i64 to: lines [from, to)).

**Input.** `V_EVENT` (112) is one record framed like a frame's
(`[kind u8][u32 length][body]`), optionally after a 9 `GRID` record (u16
grid: for that surface):

| record | body |
|---|---|
| 1 key | u8 key · u32 char · u8 mods (bit 0 shift, 1 alt, 2 ctrl, 3 super) · u8 kind (1 press, 2 repeat, 3 release) · tail: u8 more mods (bit 0 hyper, 1 meta, 2 caps lock on, 3 num lock on; a core before it refuses a mods byte above 0xF, so these never go there; absent: none) · tail: u32 shifted key (the character with Shift on the active layout) · u32 base layout key (the key at this physical place on a PC-101 US layout) · u32 text (the code point the key types with these modifiers); each 0 when not known, and absent: 0. They feed the Kitty keyboard flags 4 and 16; without them the core reads the key as a Latin layout would. · tail: u8 key flags (bit 0: Cmd/Super line-editing keys are sent in the kitty protocol form; absent: 0). key: 0 none, 1 a character (char: its unshifted lowercase value), 2 enter, 3 tab, 4 backspace, 5 escape, 6 insert, 7 delete, 8 home, 9 end, 10 page up, 11 page down, 12 up, 13 down, 14 left, 15 right, 16–27 F1–F12, 28 caps lock, 29 scroll lock, 30 num lock, 31 print screen, 32 pause, 33 menu, 34–43 keypad 0–9, 44 keypad decimal, 45 divide, 46 multiply, 47 subtract, 48 add, 49 enter, 50 equal, 51 separator (comma), 52–74 F13–F35, 75 media play, 76 pause, 77 play/pause, 78 reverse, 79 stop, 80 fast forward, 81 rewind, 82 next track, 83 previous track, 84 record, 85 volume down, 86 volume up, 87 mute, 88–93 left shift, ctrl, alt, super, hyper, meta, 94–99 the right ones, 100 ISO level 3 shift (AltGr), 101 ISO level 5 shift. A core that predates a key refuses the input |
| 2 mouse | u8 kind (0 press, 1 release, 2 motion) · u8 button (0 left, 1 middle, 2 right, 3 none) · u8 mods · u32 col · u32 row (1-based cells) · u32 px · u32 py (1-based pixels, used only when the program asked for SGR pixels; else 0) |
| 3 wheel | i16 steps (positive = up) · u8 mods · u32 col · u32 row · u32 px · u32 py |
| 4 paste | str text |
| 5 focus | bool focused |
| 6 resize | size: this attach's size, as `V_RESIZE` |
| 7 raw | bytes: what a person typed (the core keeps only what a keyboard makes); plain text goes here |
| 8 surface | u8 op · u16 grid · u16 cols · u16 rows |

The core encodes each input for the program's modes (the `HINTS` you were
sent). `V_EVENT` has no answer: an input the program did not ask for (mouse
while it does not track the mouse, focus without ?1004), a malformed one, or
any input from an observing attach, is dropped.

## Queue: internal broker per session

Each session has an internal task queue (IDs are hierarchical: session `54`, task `54#7`, thread message `54#7.3`). `TELL` enqueues a task and never writes to the PTY (Q-I3). Claims belong to the worker's session ID (`$TERM_SESSION_ID` / principal), surviving reconnects (Q-I5). Claim lease is extended by messages from the claimer. When a worker session ends or its claim lease expires, claimed tasks return to `pending` (Q-L1). Tasks are ordered by urgency (`critical > high > normal > low`, Q-I6). When queue capacity is full, `TELL` is rejected with `FAIL` 5 (`Busy`, Q-I2). Completed tasks (`--done ok|fail`) are idempotent (absorbing terminal state, Q-I4).

- `TELL` (74): u32 session · u32 seq (0 for new task; >0 for reply/done/cancel in thread) · u32 from ($TERM_SESSION_ID, 0 = outside term) · u8 action (1 Create, 2 Reply, 3 Done_Ok, 4 Done_Fail, 5 Cancel) · u8 urgency (1 Low, 2 Normal, 3 High, 4 Critical) · u32 timeout ms (0 = core default 30m) · str text (≤ 16 KiB). Cancel is the task's sender's (its principal) or a client's with control of the session (else `FAIL` 9). A `from` (and a claim's worker session) names a session the sender's process runs inside, or one it has control of (else `FAIL` 9).
  Answers `TELL_RESULT` (91): u32 session · u32 seq · u32 msg_seq (0 if no new message, >0 for created message index) · u8 state (1 Pending, 2 Claimed, 3 Done, 4 Cancelled, 5 Timeout) · u8 urgency · u8 done_result (0 None, 1 Ok, 2 Fail); or `FAIL` 5 (`Busy`) if queue cap is full.
- `QUEUE_LIST` (75): u32 session · u8 filter_state (0 = all, else 1..5) · u8 filter_urgency (0 = all, else 1..4).
  Answers `QUEUE_LIST_RESULT` (96): u32 session · u32 cap · u32 max_claim · array of `Queue_Task_Summary` (session, seq, from, state, urgency, done_result, claimer_session, claimer_principal, msg_count, text).
- `QUEUE_SHOW` (76): u32 session · u32 seq · u32 since_msg (0 = all messages, else seq > since_msg).
  Answers `QUEUE_SHOW_RESULT` (98): `Queue_Task_Summary` task · array of `Queue_Message_View` (seq, from, text).
- `QUEUE_CLAIM` (79): u32 session · u32 seq (0 = highest-urgency pending; >0 = specific task) · u32 worker_session ($TERM_SESSION_ID of worker) · u32 max_count (1..64) · u32 timeout ms · bool no_wait.
  Answers `QUEUE_CLAIM_RESULT` (100): array of claimed `Queue_Task_Summary`; or `FAIL` 7 (`Timeout`) if no pending task and no_wait, or `FAIL` 5 (`Busy`) if worker's active claims >= max_claim. It claims only the tasks its answer carries (fewer than max_count when their texts would not fit one answer). A waiting claim is served whenever its worker may claim again: a new task, one that ended (done, cancel, timeout) or was released, an expired lease, or a raised max_claim. When a worker session ends, its own waits end before its claimed tasks return to pending.
- `QUEUE_RELEASE` (101): u32 session · u32 seq · u32 worker_session → `OK` (85); returns claimed task to `pending`.
- `QUEUE_WAIT` (102): u32 session · u32 seq · u32 since_msg · u32 timeout ms · u8 wait_for (1 Done, 2 Reply).
  Answers `QUEUE_WAIT_RESULT` (120): `Queue_Task_Summary` task · u32 last_msg_seq · u32 last_msg_from · str last_msg_text.
- `QUEUE_SET` (121): u32 session · u32 max_claim (0 = unchanged) · u32 cap (0 = unchanged) → `OK` (85).
- `QUEUE_UNCLAIM_WAIT` (122): u32 session · u32 req (ticket of waiting `QUEUE_CLAIM`) → `OK` (85).

## Automation: snapshot, settle, act and lease

The primitives a term program drives sessions with ([PROGRAM.md](PROGRAM.md)
describes `p`, screens, elements and `term.flow`).

What a program shows, parsed once by the core (never raw PTY bytes), a wait
for the screen to change, and input for it. None of them resizes, scrolls or
focuses the session.
Field-by-field types are in `src/features/session_proto/msg_auto.odin`, the order
in `codec_auto.odin`.

| kind | payload | answer |
|---|---|---|
| `SNAPSHOT` (103) | u32 session · u32 history (≤ 10 000) · i64 since (< 0: none) | `SNAPSHOT_RESULT` (92) · `FAIL` 1 / 3 / 5 (a `read` is scrolling it) |
| `SETTLE` (104) | u32 session · u64 since · u32 quiet_ms · u32 timeout_ms (0: none) | `SETTLE_RESULT` (93) u32 session · u64 gen · bool exited · i32 exit_code · `FAIL` 1 / 7 |
| `ACT` (105) | u32 session · u8 kind (1 keys · 2 text · 3 mouse) · body | `ACT_RESULT` (94) u32 session · u64 gen (the generation the input went in at) · `FAIL` 1 / 2 / 3 / 5 / 8 |
| `LEASE` (106) | u32 session · str owner (1..64 bytes, shown in windows) | `OK` · `FAIL` 3 / 5 (leased, or a request runs there) |
| `LEASE_RELEASE` (107) | u32 session · bool flush (held input reaches the program) | `OK` · `FAIL` 1 (no lease of this connection) |
| `LEASE_MODE` (108) | u32 session · bool pass (a person's input goes through: a handoff) | `OK` · `FAIL` 1 |

- **Generation.** `gen` grows with every output chunk and every resize. `SETTLE`
  answers when `gen > since` and the program printed nothing for `quiet_ms`, or
  at once when the session exited. Pass the `gen` of your last snapshot.
- **Input.** The core encodes `ACT` with the modes the program has asked for
  at that moment (DECCKM, Kitty flags, ?2004, mouse mode and format), the same
  encoder the window uses. Keys: u32 n (1..64) + n × (u8 key · u32 char ·
  u8 mods); key and mods are `core/terminal/input_encode` `Key` and `Mods`
  (1 Shift, 2 Alt, 4 Ctrl, 8 Super, 16 Hyper, 32 Meta, 64 Caps Lock on,
  128 Num Lock on; a core before the last four refuses them), char is printable ASCII for `Key.Char`;
  each key is a tap (press, then release when the program reports releases).
  Text: bool paste · str (1 byte..64 KiB). Typed text is one key tap per
  character (`\n` Enter, `\t` Tab, an uppercase letter is Shift + the
  letter); a paste is one bracketed paste when the program enabled ?2004
  (an embedded `ESC [201~` is dropped), else typed. Mouse: u8 kind (0 press,
  1 release, 2 motion, 3 wheel up, 4 wheel down) · u8 button (0 left,
  1 middle, 2 right, 3 none) · u8 mods · u16 col · u16 row (1-based cells).
  A wheel goes where the window's wheel goes (`input_encode.wheel_route`):
  a report when the program tracks the mouse, else cursor up/down on the
  alternate screen under ?1007; `FAIL` 5 with the reason under ?1007 l and on
  the main screen, where the wheel would scroll a viewer's view.
- **Lease.** One connection may hold a session's input. While it does, input
  from anyone else (`ACT`, `SEND`, `SIGNAL`, `SESSION_SIZE`, a history `READ`
  of a full-screen program) gets `FAIL` 5, and what people type in windows is
  held (≤ 64 KiB) unless pass mode is on. Tasks in the session queue are not input: a `TELL` (74)
  still reaches workers and never enters the PTY. The owner gets `LEASE_EVENT` (95) frames at any time: u32
  session · u8 kind (1 Human, 2 Takeover, 3 Exited, 4 Removed) · bool
  interrupt (^C or Esc) · u32 bytes held · i32 exit code · str bytes typed.
  The lease ends on `LEASE_RELEASE`, when the owner's connection closes (held
  input is dropped), when a window sends `V_TAKEOVER` (109) on its attach
  channel after the person confirmed, or when the session exits or is killed.
- **Lines.** A line number is `top_line + row`; it stays the same as the line
  scrolls into history. `history` returns at most that many lines above the
  screen, only lines `>= since` when since is set: pass the last `top_line` to
  get what scrolled off since then. `history_truncated` says more matched.
- **Result.** A head (gen, size, `top_line`, cursor, modes: alt screen, DECCKM,
  ?2004, ?1004, ?2026, Kitty flags, mouse mode and format; OSC 133 state and
  the last command's output as lines [output_start, output_end) (-1: none / still
  running); exit; OSC 7501 state, app, kind, message; title; process), then
  u32 n + n history rows, u32 n + n screen rows, u32 n + n links (u16 id ·
  str uri). A row is i64 line · bool wrap · bool prompt · u32 n + n runs; a
  run is u16 cells (a wide character counts 2) · u8 fg · u8 bg · bool rgb fg ·
  bool rgb bg · 3 × u8 fg rgb · 3 × u8 bg rgb · u8 style bits (bold, dim,
  italic, underline, inverse, strike, blink, hidden) · u8 underline shape ·
  u16 link · str text. Rows end at their last cell with content or
  attributes. fg 7 / bg 0 are also the defaults: the snapshot does not tell
  them apart (the grid and state sync do: a palette colour there). A snapshot that does not fit in one frame drops history first.

## Transports: the adapter's control channel

A term program that runs `term.transport` (docs/PROGRAM.md) starts an
adapter, a process of any language that bridges a protocol (iroh, ssh, a
socket), with a control socket as its **fd 3** (stdin is /dev/null, stdout
goes to the program's stderr). It is framed like the session link —
`[kind u8][channel u32 = 0][len u32][payload]` — and the adapter never
speaks the session link on it:

| kind | way | payload |
|---|---|---|
| 16 `HELLO` | term → adapter, first | u32 control version (1) · u32 session link version (major<<16 \| minor<<8 \| patch) |
| 17 `OPEN` | adapter → term | u32 id (the adapter's, for one party) · str claim (≤ 4096 bytes, opaque to term) |
| 18 `CHANNEL` | term → adapter, with an fd | u32 id · bool control · bool create |
| 19 `REFUSE` | term → adapter | u32 id · str reason |

`CHANNEL` comes as kind 255 whose payload is `[18]` + body, with one fd
(SCM_RIGHTS; the n-th such frame owns the n-th fd received). The fd is a
session link **past HELLO**, non-blocking, narrowed to the party's grant
and acting as its principal (`NARROW` above): the adapter carries the
party's frames on it as they are, or speaks it itself. The core holds it to
that grant whatever comes; `control` false means the adapter need not take
input at all. The link idles out like any client (send something every
20 s). Unknown kinds are ignored.

Up to 32 `OPEN`s may wait for an answer; the next is refused at once. An
`OPEN` with an id that still waits, a malformed frame, an fd from the
adapter or a frame on another channel breaks the channel: the adapter is
stopped. It is stopped with its whole process group (SIGTERM, then SIGKILL
after 1 s) when the program lets it go, so every channel it was handed
closes with it.

## Stdio transport: a session link over any pipe

`term transport stdio --principal <name> [--mode observe|control]
[--create] [--session <id>]… [--expires <s>]` connects to the core, narrows
its connection to that grant and principal (`NARROW` above), writes one line
to stdout, then carries bytes between its stdin/stdout and that connection
until either side ends:

```
term-stdio 1 <session link version, e.g. 0.16.0> <observe|control>\n
```

After the line, the pipe *is* the session link past HELLO: send frames with
`u32 req` as usual, starting at any `req`. Whoever runs the command picks the
grant, so the party at the other end cannot: over ssh, one forced command per
key in `authorized_keys`:

```
command="term transport stdio --principal ssh:laptop --mode control --create",no-pty ssh-ed25519 AAAA… laptop
```

Use `ssh -T` (no pty: a pty would rewrite the bytes). Exit codes: 0 the pipe
or the core ended, 1 bad flags or principal (or no core could be started), 5
the grant was refused.

## Remote helpers: `term client connect | attach <scheme>:<target>`

Term knows no network protocol. For `<scheme>:<target>` (scheme: a letter,
then letters, digits, `+` or `-`) it runs `term-adapter-<scheme> connect
<target> <dir>` from PATH, where `<dir>` is a fresh private (0700) directory.
The helper:

- creates `<dir>/core.sock` once it reaches the other machine: a unix socket
  where each connection is a whole session link to it, HELLO included (so a
  helper whose far end is past HELLO, like `term transport stdio`, answers
  HELLO itself with the version of the preamble);
- gets the user's terminal as stdin (a password or host-key prompt) and
  stderr for stdout and stderr: it prints nothing else;
- exits non-zero, before making the socket, when it cannot connect; ends on
  SIGTERM (SIGKILL a second later), and by itself when its parent is gone
  (connect killed -9: a session kill does that); leaves nothing outside
  `<dir>` (a connect removes the dirs of dead connects, `<dir>` names the pid).

`connect … [-- <command…>]` then runs the command (default `$SHELL`) with
`TERM_SESSION_DIR=<dir>` and no `TERM_SESSION_ID`, so every term command in
it reaches the other machine, and exits with its code; when the helper ends
first, the command gets SIGHUP and connect exits 1. `attach <scheme>:<target>
<id>` is connect running `term client attach <id> --tty`. Either way the
helper is stopped and `<dir>` removed at the end.

## Example: list sessions in Python

```python
import itertools, os, socket, struct

reqs = itertools.count(1)
def frame(kind, payload=b"", req=None):  # channel 0; HELLO has no req
    if req is not None: payload = struct.pack("<I", req) + payload
    return struct.pack("<BII", kind, 0, len(payload)) + payload
def s(text): b = text.encode(); return struct.pack("<I", len(b)) + b

def read_frame(sock):
    kind, _, n = struct.unpack("<BII", sock.recv(9, socket.MSG_WAITALL))
    return kind, sock.recv(n, socket.MSG_WAITALL) if n else b""

def call(sock, kind, payload):
    """Sends one request; its final answer (kind, payload after req)."""
    req = next(reqs)
    sock.sendall(frame(kind, payload, req))
    while True:
        k, p = read_frame(sock)
        if len(p) >= 4 and struct.unpack_from("<I", p)[0] == req: return k, p[4:]  # 84 = FAIL

path = os.path.join(os.environ.get("TERM_SESSION_DIR") or
                    f"{os.environ.get('TMPDIR', '/tmp').rstrip('/')}/term-{os.getuid()}", "core.sock")
sock = socket.socket(socket.AF_UNIX); sock.connect(path)
sock.sendall(frame(10, struct.pack("<IBQ", 0x001000, 4, 0) + s("example")))
assert read_frame(sock)[0] == 10                        # the core's HELLO

kind, payload = call(sock, 60, b"")  # LIST (60) → SESSIONS (80)
count = struct.unpack_from("<I", payload)[0]
print(f"Term has {count} active session(s)")
```

## History

The history tier serves finished command blocks and their metadata over a separate unix socket.

| | |
|---|---|
| Socket | `$TERM_SESSION_DIR/history.sock`, default `$TMPDIR/term-<uid>/history.sock` |
| Who may connect | the same uid only (peer uid checked by server) |
| Protocol name | `"term history"` |
| Wire version | **0.1.0** (`0x000100`) |
| Allowed roles | `Cli` (4) only; connecting with `Viewer` (3) is rejected |

Framing and envelope are identical to the session protocol (9-byte frame header, channel 0, `u32 req` on requests and answers, 1 MiB payload limit).

### Requests and Answers

#### `HISTORY_LIST` (30)

Lists metadata of finished blocks recorded for a session.

Request body:
- `session: u32`

Answer: `HISTORY_LIST_RESULT` (31)
- `n: u32` — count of block metadata entries
- For each entry:
  - `id: u32`
  - `source: u8` (0 None, 1 Osc133, 2 Pgrp, 3 Unstructured)
  - `command: str`
  - `has_exit: bool`
  - `exit: i32`
  - `status: u8` (0 None, 1 Ok, 2 Error)
  - `cwd: str`
  - `started_ns: i64`
  - `ended_ns: i64`
  - `lines: u32`
  - `gap: bool`
  - `alt: bool`
  - `truncated: bool`

#### `HISTORY_READ` (32)

Reads a finished block with pagination. If payload exceeds 1 MiB, the server returns as many whole lines as fit; the client continues reading subsequent lines by passing the next `from_line`.

Request body:
- `session: u32`
- `sel: u8` (0 = last, 1 = nth from back, 2 = block id)
- `arg: u32` (ignored for last; n for nth; block id for id)
- `from_line: u32` (starting line offset)
- `max_lines: u32` (0 = as many as fit in payload)

Answer: `HISTORY_BLOCK` (33)
- Metadata (same layout as in `HISTORY_LIST_RESULT`):
  - `id: u32`, `source: u8`, `command: str`, `has_exit: bool`, `exit: i32`, `status: u8`, `cwd: str`, `started_ns: i64`, `ended_ns: i64`, `lines: u32`, `gap: bool`, `alt: bool`, `truncated: bool`
- `total_lines: u32`
- `from_line: u32`
- `n: u32`
- `n × str line`

Errors:
- `FAIL` 1 `Not_Found`: session or block does not exist
- `FAIL` 3 `Bad_Request`: invalid selector (`sel` > 2) or malformed payload

