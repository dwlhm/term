# term session protocol

Every `term session` verb is a thin client of one unix socket. Any program can
speak it directly, without spawning the CLI: an app that answers requests for
an endpoint, a forked tool that asks a session for something, a daemon.

## Connecting

| | |
|---|---|
| Socket | `$TERM_SESSION_DIR/core.sock`, default `$TMPDIR/term-<uid>/core.sock` (`/tmp` when `TMPDIR` is unset) |
| Who may connect | the same uid only (the core checks the peer) |
| Your own session | `$TERM_SESSION_ID` (set in every program a session runs) |

The core runs while a window or a session exists. `term session ls` (or
`term session new …`) starts it when nothing runs.

## Framing and encoding

Wire version **0.4.0** (the session link; the core ↔ holder link stays 0.0.2).
A frame is `[kind u8][channel u32][length u32][payload]`, 9-byte header, at
most 1 MiB of payload. Requests and answers use channel 0. Every integer is
little-endian. `bool` is one byte (0 or 1). `str` is a `u32` byte length
followed by UTF-8 bytes, without a terminator. Enums are `u8`.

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
| version | u32 | `0x000400` (major<<16 · minor<<8 · patch = 0.4.0) |
| role | u8 | 4 (a client: `Cli`) |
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

Each request gets exactly one final answer: its answer kind or `FAIL`. Some
get progress answers before it (`TELL`, `RESULT`). The core answers by itself
a request with `req` 0, a `req` still open, an unknown kind or a body that does
not decode (`FAIL` 3), and the 33rd request open at once (`FAIL` 5).

FAIL codes: 1 Not_Found · 2 Exited (a request ended) · 3 Bad_Request ·
4 Spawn_Failed · 5 Busy · 7 Timeout · 8 Unsupported (the program did not
ask for that input: mouse reports, a key it has no encoding for) ·
9 Forbidden (the client's grant does not allow it). 6 is the handshake's
alone.

**Grants.** A client of the same uid on the local socket may do everything.
`NARROW` (116: bool control (false = observe) · bool create · bool all
sessions · u32 n · n × u32 session · i64 expires_unix (0 = never), then
optionally str principal) answers `OK` and leaves the connection only that,
for good: a narrowing that would widen anything fails 9. A principal names
who the connection acts as from then on (what it creates is that
principal's): only a connection that still has the local grant may name one,
so it is named once; it is ≤ 64 bytes of text without control characters
and never `local` (else 3). A transport names it before handing the
connection to an adapter (see Transports). Every request is then checked: CREATE needs
create; reading a session (ATTACH, READ, OBSERVE, WATCH, SNAPSHOT, SETTLE,
ELEMENTS) needs it in scope; SEND, SIGNAL, ACT, SESSION_SIZE, LEASE, TELL,
NEXT, UNLISTEN, ANSWER and PROGRESS need control as well; KILL needs a session of the
client's own principal; SHUTDOWN needs the local transport. CANCEL needs the
request's sender (its principal) or control of its session; RESULT needs its
sender. An observe client's attach only
watches, `LIST` and row events show only sessions in scope.

**Clients** (local transport only, else 9). `CLIENTS` (117) answers
`CLIENTS_RESULT` (99): u32 n, then per client u32 id · u8 role · bool
control · bool local · str principal · u32 idle seconds · u32 n · n × (u32
session · bool observe · bool frames). `CLIENT_KICK` (118, u32 client)
drops it; `CLIENT_DETACH` (119, u32 client · u32 session, 0 = all) ends its
attaches and leaves it connected. Both answer `OK` or 1 Not_Found.

## Sessions

`LIST` (60) answers `SESSIONS` (80): u32 count, then one row per session. A row is:
`u32 id · u8 state (1 Idle, 2 Busy, 3 Exited) · bool active · bool attached · u32 pid · u32 elapsed_s · u32 quiet_s · i32 exit_code · u16 cols · u16 rows · u32 cmd_seq · i32 last_cmd_exit · bool has_cmd_exit · str name · str process · str cwd · str title · str status (OSC 7501) · str controller (the lease owner) · bool controller_pass · u32 listening (workers waiting in NEXT) · u32 serving (requests to it that run)`

### Reactive Command Tracking
Each session tracks command execution sequence and completion:
- `cmd_seq`: Monotonically incrementing command sequence number (from OSC 133 prompt markers).
- `has_cmd_exit`: True when the previous command has finished with an exit status.
- `last_cmd_exit`: The exit status of the previous command.

`CREATE` (61: a Spawn_Msg, then u64 caps · u64 budget min · u64 budget max ·
u32 model) and `ATTACH` (63: u32 session · size · bool observe · u64 caps ·
u64 budget min · u64 budget max · u32 model) answer `ATTACHED` (82): u32
session · u32 channel · u64 granted caps · u32 core model. `model` is the
state_sync model version (major<<16 · minor<<8 · patch); a state-sync attach
whose model the core cannot serve (before 1.0: another major or minor) fails
with 8 and a reason naming both versions. The core is the only parser: an attach never gets PTY bytes to
parse and never types bytes. Caps (state_sync `Cap` bits) pick what it gets:

- **State sync** (bit 0 `STATE_SYNC`, with 1 `SEMANTIC_INPUT`, 2 `IMAGES`,
  6 `IMAGE_SHM` …): `DATA` (0) carries u32-length-prefixed state_sync frames
  (`packages/state_sync/wire`); you acknowledge each with `V_FRAME_ACK` (111)
  and send input as `V_EVENT` (112), one semantic input the core encodes for
  the program's modes and sanitizes (a raw input keeps only what a person
  could type). `V_HISTORY_REQ` (113) and `V_IMAGE_REQ` (114) fetch history and
  image pixels.
- **Raw stream** (bit 5 `RAW_STREAM` alone): read-only (always observe);
  `DATA` is the program's output as it came, for recorders that parse it
  themselves. A reader that falls behind has the stream closed (no repaint).
- **None**: `ATTACH` fails (8 Unsupported); `CREATE` only creates the session
  (channel 0), for someone else to attach (`term session new`).

`DATA` is limited by credit: send `CREDIT` (1, u32 bytes) on the channel for
what you consumed. `V_RESIZE` (71, a size with pixels) makes the attach the
size owner. Detaching is `CLOSE` (2) on the channel; the core closes it the
same way when the session ends.

The other verbs (`observe`, `read`, `send`, `signal`, `watch`, `new`) are in
`src/features/session_proto/msg.odin` and `msg_req.odin`, next to the message
numbers.

## Requests: tell, next, answer, result

One party asks a session to process something and gets exactly one result
back. A worker of that session (any client: a program, an agent's CLI) waits
in `NEXT` and takes it; there is no queue, so with no worker waiting a `TELL`
is rejected at once. Bodies, progress and results have control bytes other
than newline and tab dropped (they are printed into terminals).

- `TELL` (74): u32 to · u32 from (the sender's own session, 0 = outside term;
  a session that is gone counts as 0, one out of the client's scope fails 9) ·
  u32 timeout ms (0 = 30 min) · u64 parent (the request of `from` this one
  serves; 0 = the only one `from` runs) · bool wait · str body (≤ 16 KiB).
  Answers `TELL_RESULT` (89): u64 id · u8 phase (1 Accepted, 2 Rejected,
  3 Running, 4 Progress, 5 Finished) · u8 reject (1 Empty, 2 Too_Large,
  3 Busy: its workers are all taken, 4 Not_Listening, 5 Full: 32 requests run)
  · u8 status (0 Done, 1 Failed, 2 Cancelled, 3 Timeout, 4 Error) · u32 from ·
  u32 to · str progress · str text (≤ 64 KiB, head and tail kept). With wait,
  Accepted and every progress note come as `TELL_PROGRESS` (96) and the
  Finished result is the final answer.
- `NEXT` (76): u32 session · u32 timeout ms (0 = until one comes) · bool hold.
  Answers `REQUEST` (91): u64 id · u32 from · u64 parent · str body; `FAIL` 7
  when the timeout passes, 2 when the session ends. hold: the request ends
  with Error when this connection goes; without it, any client with control
  of the session may answer it later. The worker that took it gets
  `REQUEST_ENDED` (98, req 0: u32 session · u64 id · u8 status) when it ends
  without its answer (timeout, cancel, the sender gone).
- `UNLISTEN` (102): u32 session · u32 req (the `NEXT` this connection sent
  with that req) → `OK`, and that `NEXT` fails 1; or `FAIL` 1 when no such
  `NEXT` waits. A client that stops waiting withdraws it, so it takes no
  request nobody would handle.
- `ANSWER` (79) ends it, `PROGRESS` (100) replaces its progress note: u32
  session (the one it went to) · u64 id · bool failed · str text → `OK`, or
  `FAIL` 1 (unknown), 3 (another session's), 2 (it already ended).
- `CANCEL` (75, u64 id) → `OK` or 1. `RESULT` (101): bool wait · bool follow
  (progress too) · u32 timeout ms · u32 n (1..8) · n × u64 id → `TELL_RESULT`
  Running or Finished (without wait: the first id now; with wait: when one
  ends, `FAIL` 7 at the timeout). The sender reading a Finished result takes
  it; a result nobody reads is kept 10 minutes.
- A request ends with Cancelled when its sender cancels it, a waiting sender's
  connection goes, the sender's session ends, or the request it served ends
  (a chain unwinds); with Error when its session ends or its holding worker
  goes; with Timeout at its deadline.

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
  (1 Shift, 2 Alt, 4 Ctrl, 8 Super), char is printable ASCII for `Key.Char`;
  each key is a tap (press, then release when the program reports releases).
  Text: bool paste · str (1 byte..64 KiB). Typed text is one key tap per
  character (`\n` Enter, `\t` Tab, an uppercase letter is Shift + the
  letter); a paste is one bracketed paste when the program enabled ?2004
  (an embedded `ESC [201~` is dropped), else typed. Mouse: u8 kind (0 press,
  1 release, 2 motion, 3 wheel up, 4 wheel down) · u8 button (0 left,
  1 middle, 2 right, 3 none) · u8 mods · u16 col · u16 row (1-based cells).
- **Lease.** One connection may hold a session's input. While it does, input
  from anyone else (`ACT`, `SEND`, `SIGNAL`, `SESSION_SIZE`, a history `READ`
  of a full-screen program) gets `FAIL` 5, and what people type in windows is
  held (≤ 64 KiB) unless pass mode is on. Requests are not input: a `TELL`
  still reaches the session's workers. The owner gets `LEASE_EVENT` (95) frames at any time: u32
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
  attributes. fg 7 / bg 0 are also the defaults: the grid does not tell them
  apart. A snapshot that does not fit in one frame drops history first.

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
sock.sendall(frame(10, struct.pack("<IBQ", 0x000400, 4, 0) + s("example")))
assert read_frame(sock)[0] == 10                        # the core's HELLO

kind, payload = call(sock, 60, b"")  # LIST (60) → SESSIONS (80)
count = struct.unpack_from("<I", payload)[0]
print(f"Term has {count} active session(s)")
```
