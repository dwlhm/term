package feature_session_core

// The core tier (`libexec/term/core`): one headless Terminal per session, fed by the
// holders that own the programs, served to viewers and the `term session` CLI.
//
// Invariants:
// 1. Single-threaded wait loop (an ipc.Poll_Set); deadline = the nearest one, none when idle.
// 2. Buffers are allocated at start, per session at create/adopt and per
//    connection at accept; the steady-state loop does not allocate.
// 3. Every byte a program prints reaches its Terminal, the only parser (D1),
//    which answers its queries; viewers get frames, a raw-stream reader the
//    bytes as they came.
// 4. A viewer never blocks a program: a slow one jumps to the newest frame
//    (D3); a raw-stream reader that falls behind is closed.
// 5. Sessions outlive viewers. The core exits only when no session and no
//    viewer is left for its grace (CORE_GRACE_MS, env TERM_CORE_GRACE_MS),
//    after telling every holder to shut down.

import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:time"
import terminal "../../core/terminal"
import proto "../session_proto"
import ipc "../../platform/ipc"
import session "../session"
import ss "../../../packages/state_sync"
import ssb "../../../packages/state_sync/build"

CORE_MAX_SESSIONS :: 256
CORE_MAX_HOLDERS  :: 4
CORE_MAX_VIEWERS  :: 16
CORE_MAX_ATTACH   :: 8
CORE_GRACE_MS     :: 3000
CORE_PROC_WAIT_MS :: 300 // LIST waits this long for fresh foreground info
CORE_TEXT_HISTORY_MAX :: 10_000 // scrollback lines a read or a stitch returns at most
CORE_SETTLE_MS :: 250 // output quiet this long → refresh the foreground process (titles, active)
CORE_HOLDER_CTL   :: 2 << 20
CORE_ANSWER_MAX   :: ipc.STREAM_MAX_PAYLOAD - 4 // a channel 0 answer also carries its u32 req
CORE_MAX_LISTS    :: 32  // LISTs waiting for foreground info at once
CORE_BUSY_REASON  :: "the session core already serves its maximum of windows and commands"
CORE_POISON_CRASHES :: 3 // recent core crashes after which tails are not replayed

Core_Holder :: struct {
	used:     bool,
	welcomed: bool,
	current:  bool, // our build: new sessions go here
	poisoned: bool, // its tails keep crashing cores: rebuild screens without them
	handover: bool, // the last core left on purpose: tails are unanswered output
	instance: u64,
	link:     ipc.Link,
	broken:   bool, // a control frame did not fit: dropped after this round
	dropping: bool, // input is being dropped (logged once per burst)
	path_buf: [128]u8,
	path_len: int, // its socket: removed when the holder dies without unlinking it
}

Core_Attach :: struct {
	used:       bool,
	observe:    bool,
	peer:       ipc.Peer,
	channel:    u32,
	size:       proto.Size_Msg,
	active_ns:  i64,
	sync:       ^ss.Attach_Sync, // nil = a raw-stream attach (read-only bytes, Q4)
	frame_gen:  u64, // the session gen the last frame showed
	events:     [dynamic]ss.Event, // for its next frame; strings owned here
	px_wait:    [dynamic]u64,      // pixel hashes the viewer asked for, not sent yet (core_sync_pixels.odin)
	px_off:     int,               // bytes of px_wait[0] already streamed (a viewer without fds)
}

Core_Link :: struct {
	core: ^Core,
	id:   u32,
}

Ref_Entry :: struct {
	id:   u32,
	role: u8,
	text: string,
}

Core_Session :: struct {
	used:              bool,
	owner:             Principal, // the principal of the client that created it
	exited:            bool,
	proc_pending:      bool,
	settle_due_ns:     i64, // output settles then: foreground process query (0 = nothing due)
	size:              proto.Size_Msg, // what the size owner asked for last (cells and pixels), applied
	id:                u32,
	holder:            int,
	started_unix:      i64,
	row_hash:          u64,
	exit:              proto.Exit_Msg,
	sess:              ^session.Terminal_Session,
	link:              Core_Link,
	stitch:            ^Stitch_State, // nil until a read asks for alt-screen history
	attaches:          [CORE_MAX_ATTACH]Core_Attach,
	last_prompt_state: proto.Prompt_State,
	last_status_state: u8,
	last_cmd_seq:      u32,
	output_ns:         i64, // when its program last printed (or the session began)
	last_sigint_ns:    i64, // last SIGINT sent (cancel throttle C7)
	lease:             Core_Lease, // an automation holding its input (core_auto_lease.odin)
	gen:               u64, // screen generation: +1 per output chunk or resize (MSG_SNAPSHOT / MSG_SETTLE)
	input_gen:         u64, // screen generation when input was last received (ACT, send, window typing)
	prompt_gen:        u64, // screen generation when OSC 133 prompt was last observed
	status_gen:        u64, // screen generation when OSC 7501 status last changed
	name_buf:          [64]u8,
	name_len:          int,
	ref_table:         [dynamic]Ref_Entry,
	next_ref_id:       u32,
}

core_session_name :: proc(s: ^Core_Session) -> string {
	return string(s.name_buf[:s.name_len])
}

// Core_Viewer: one peer of the session Server (a window or a CLI), from
// Peer_Joined to Peer_Left. Requests it left open answer nobody.
Core_Viewer :: struct {
	used:      bool,
	peer:      ipc.Peer,
	role:      proto.Stream_Role,
	grant:     ss.Grant, // what it may do (core_grant.odin)
	scope:     [proto.NARROW_MAX_SESSIONS]u32, // grant.sessions points here
	principal: Principal,
	active_ns: i64, // it last sent anything
}

// Core_List: a LIST waiting (≤ CORE_PROC_WAIT_MS) for fresh foreground info.
Core_List :: struct {
	used:   bool,
	req:    ipc.Request,
	due_ns: i64,
}

Core :: struct {
	dir_buf:     [256]u8,
	dir:         string,
	build_buf:   [64]u8,
	build:       string,
	srv:         ipc.Server, // the session link: core.sock
	next_id:     u32,
	empty_since: i64,
	grace_ns:    i64,
	owned:       bool, // SESSION_OWNED_ENV: sessions end with the owner's last viewer
	set:         ipc.Poll_Set, // core_request_stop / SIGTERM poke it
	holders:     [CORE_MAX_HOLDERS]Core_Holder,
	sessions:    [CORE_MAX_SESSIONS]Core_Session,
	viewers:     [CORE_MAX_VIEWERS]Core_Viewer,
	lists:       [CORE_MAX_LISTS]Core_List,
	watchers:    [CORE_MAX_WATCHERS]Core_Watcher,
	settles:     [CORE_MAX_SETTLES]Core_Settle,
	requests:    Core_Requests, // core_request.odin
	replies:     [dynamic]u8,
	paint:       [dynamic]u8,
	text:        [dynamic]u8, // MSG_READ answer, MSG_SNAPSHOT row text
	snap_runs:   [dynamic]proto.Snap_Run, // one snapshot row
	snap_cells:  [dynamic]ssb.Cell_Run, // one snapshot row as extracted; its text in c.text
	snap_links:  [dynamic]u16, // OSC 8 ids one snapshot refers to
	act:         [dynamic]u8, // one MSG_ACT's encoded input
	frame_out:   [dynamic]u8, // one encoded state-sync frame
	frame_arena: virtual.Arena, // one frame being built; freed after it is encoded
	msg:         []u8, // one encoded payload
}

@(private)
_now :: proc() -> i64 { return time.tick_now()._nsec }

@(private)
_now_unix :: proc() -> i64 { return time.to_unix_seconds(time.now()) }

// core_new allocates a core and every buffer its loop uses (no sockets yet).
core_new :: proc() -> ^Core {
	c := new(Core)
	c.build = proto.build_id(c.build_buf[:])
	c.next_id = 1
	c.grace_ns = _grace_ms() * 1_000_000
	owned_buf: [64]u8 // lookup_env also stores the key here
	c.owned = os.get_env(owned_buf[:], proto.SESSION_OWNED_ENV) == "1"
	c.msg = make([]u8, CORE_ANSWER_MAX)
	core_requests_init(&c.requests)
	reserve(&c.replies, 4096)
	reserve(&c.paint, 1 << 20)
	return c
}

// core_run serves until no session and no viewer is left. 0 = clean exit or
// another core already serves this session dir.
core_run :: proc() -> int {
	c := core_new()
	defer core_destroy(c)
	if err := ipc.poll_set_init(&c.set, CORE_MAX_POLL); err.kind != .None do return 1
	if err := core_listen(c); err.kind != .None do return 0 if err.kind == .Already_Running else 1
	_stop_open(c)
	_install_stop_signals()
	core_adopt_holders(c)
	if core_current_holder(c) < 0 && !core_start_holder(c) do return 1
	c.empty_since = _now()
	for !_stop_is_requested() && !_shutdown_is_requested() && !_core_done(c) do _core_step(c)
	if _stop_is_requested() {
		core_handover(c)
	} else {
		core_shutdown_holders(c)
		_remove_private_dir(c)
	}
	return 0
}

@(private = "file")
_grace_ms :: proc() -> i64 {
	buf: [32]u8
	if v, ok := strconv.parse_int(os.get_env(buf[:], "TERM_CORE_GRACE_MS")); ok && v >= 0 do return i64(v)
	return CORE_GRACE_MS
}

core_destroy :: proc(c: ^Core) {
	_stop_close(c)
	ipc.server_close(&c.srv)
	for &h in c.holders do if h.used do ipc.link_close(&h.link)
	for &s in c.sessions do if s.used do core_session_free(c, &s)
	core_requests_destroy(&c.requests)
	delete(c.replies)
	delete(c.paint)
	delete(c.text)
	delete(c.snap_runs)
	delete(c.snap_cells)
	delete(c.snap_links)
	delete(c.act)
	delete(c.frame_out)
	virtual.arena_destroy(&c.frame_arena)
	delete(c.msg)
	ipc.poll_set_destroy(&c.set)
	free(c)
}

// _core_done: nothing left to serve for a whole grace period.
@(private = "file")
_core_done :: proc(c: ^Core) -> bool {
	if core_session_count(c) > 0 || _viewer_count(c) > 0 {
		c.empty_since = 0
		return false
	}
	if c.empty_since == 0 do c.empty_since = _now()
	return _now() - c.empty_since >= c.grace_ns
}

@(private = "file")
_viewer_count :: proc(c: ^Core) -> int {
	n := 0
	for &v in c.viewers do if v.used do n += 1
	return n
}
