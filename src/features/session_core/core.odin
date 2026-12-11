package feature_session_core

// Headless core tier (`libexec/term/core`): one Terminal per session.

import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:time"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import ipc "../../../packages/ipc"
import ss "../../../packages/state_sync"
import ssb "../../../packages/state_sync/build"
import pal "../../../packages/vt/palette"
import hl "../../../packages/headless"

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
CORE_POISON_CRASHES :: 3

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
	admit:        proto.Grant_Class, // the class that admitted it: checked again on every use, as that use
	used_classes: bit_set[proto.Grant_Class],
	used_counts:  [proto.Grant_Class]u32,
	theme:        Maybe(pal.Palette), // the colours this viewer draws (V_THEME); nil = none sent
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
	exited:              bool,
	replaying:           bool,
	proc_pending:        bool,
	settle_due_ns:       i64, // output settles then: foreground process query (0 = nothing due)
	state_settle_due_ns: i64, // quiet with pgrp=shell: SettleToPrompt deadline (0 = none)
	sm:                  hl.Session_SM,
	size:              proto.Size_Msg, // what the size owner asked for last (cells and pixels), applied
	id:                u32,
	holder:            int,
	notify:            u32, // session that gets the exit/blocked report line (0 = none)
	started_unix:      i64,
	row_hash:          u64,
	exit:              proto.Exit_Msg,
	sess:              ^hl.Session, // its terminal, process and command (packages/headless)
	link:              Core_Link,
	stitch:            ^Stitch_State, // nil until a read asks for alt-screen history
	attaches:          [CORE_MAX_ATTACH]Core_Attach,
	last_prompt_state: proto.Prompt_State,
	last_status_state: u8,
	last_cmd_seq:      u32,
	output_ns:         i64, // when its program last printed (or the session began)
	last_sigint_ns:    i64, // last SIGINT sent (cancel throttle C7)
	lease:             Core_Lease, // an automation holding its input (core_auto_lease.odin)
	pair:              Core_Pairing, // one in-flight E2E pairing (core_pair.odin)
	gen:               u64, // screen gen: +1 per output/resize
	input_gen:         u64, // screen gen when input last received
	prompt_gen:        u64,
	status_gen:        u64,
	name_buf:          [CORE_SESSION_NAME_MAX]u8,
	name_len:          int,
	ref_table:         [dynamic]Ref_Entry,
	next_ref_id:       u32,
	block:             Core_Block,
	next_block_id:     u32,
	block_sub_mask:    bit_set[0..<CORE_MAX_VIEWERS; u16],
	block_gap_mask:    bit_set[0..<CORE_MAX_VIEWERS; u16],
	block_gap_id:      [CORE_MAX_VIEWERS]u32,
	px_cache:          Pixel_Cache,
}

CORE_SESSION_NAME_MAX :: 64

core_session_name :: proc(s: ^Core_Session) -> string {
	return string(s.name_buf[:s.name_len])
}

// Core_List: a LIST waiting (≤ CORE_PROC_WAIT_MS) for fresh foreground info.
Core_List :: struct {
	used:   bool,
	req:    ipc.Request,
	due_ns: i64,
}

// HOME_MAX: the longest $HOME the core keeps (a longer one is cut).
HOME_MAX :: 1024

Core :: struct {
	clock:       Core_Clock, // stamped by the runner each step (core_clock_read)
	home_buf:    [HOME_MAX]u8,
	home:        string, // $HOME in home_buf, read by the runner (core_run); titles show it as "~"
	dir_buf:     [256]u8,
	dir:         string,
	build_buf:   [64]u8,
	build:       string,
	srv:         ipc.Server, // the session link: core.sock
	next_id:     u32,
	empty_since: i64,
	grace_ns:    i64, // in effect: the start grace until anything was served, then idle_ns
	idle_ns:     i64, // TERM_CORE_GRACE_MS: how long the core stays once it is empty again
	owned:       bool, // SESSION_OWNED_ENV: sessions end with the owner's last viewer
	set:         ipc.Poll_Set, // core_request_stop / SIGTERM poke it
	holders:     [CORE_MAX_HOLDERS]Core_Holder,
	sessions:    [CORE_MAX_SESSIONS]Core_Session,
	viewers:     [CORE_MAX_VIEWERS]Core_Viewer,
	guests:      Core_Guests, // core_guest.odin
	kept:        [CORE_MAX_SESSIONS]Core_Kept_Session, // owners and names no holder handed over yet (core_grant_state.odin)
	state_dirty: bool, // grants.state is behind: written at the end of the round
	state_buf:   []u8, // grants.state as encoded (core_grant_state.odin)
	lists:       [CORE_MAX_LISTS]Core_List,
	watchers:    [CORE_MAX_WATCHERS]Core_Watcher,
	settles:     [CORE_MAX_SETTLES]Core_Settle,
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

// Core_Clock: the time the core acts at. Its runner stamps it once per step
// (core_clock_read); the session logic reads no clock of its own, so a test
// can drive it with any time.
Core_Clock :: struct {
	mono_ns: i64, // monotonic: deadlines and durations
	unix_ns: i64, // wall clock: what people and programs are told
}

// core_clock_read: the clock now. Only the runner calls it.
core_clock_read :: proc() -> Core_Clock {
	return {mono_ns = time.tick_now()._nsec, unix_ns = time.to_unix_nanoseconds(time.now())}
}

// core_new allocates a core and every buffer its loop uses (no sockets yet).
core_new :: proc() -> ^Core {
	c := new(Core)
	c.build = rt.build_id(c.build_buf[:])
	c.next_id = 1
	// The override shortens only the idle exit: the first viewer always gets the
	// full start grace, however slowly a loaded machine schedules it.
	c.idle_ns = _grace_ms() * 1_000_000
	c.grace_ns = max(c.idle_ns, CORE_GRACE_MS * 1_000_000)
	owned_buf: [64]u8 // lookup_env also stores the key here
	c.owned = os.get_env(owned_buf[:], rt.SESSION_OWNED_ENV) == "1"
	c.msg = make([]u8, CORE_ANSWER_MAX)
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
	c.clock = core_clock_read()
	c.home = string(c.home_buf[:copy(c.home_buf[:], os.get_env(rt.HOME_ENV, context.temp_allocator))])
	core_start_history()
	core_state_load(c) // before anyone is served: the adoption below already serves viewers
	core_adopt_holders(c)
	if core_current_holder(c) < 0 && !core_start_holder(c) do return 1
	c.empty_since = c.clock.mono_ns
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
	delete(c.replies)
	delete(c.state_buf)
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
		c.grace_ns = c.idle_ns
		return false
	}
	if c.empty_since == 0 do c.empty_since = c.clock.mono_ns
	return c.clock.mono_ns - c.empty_since >= c.grace_ns
}

@(private = "file")
_viewer_count :: proc(c: ^Core) -> int {
	n := 0
	for &v in c.viewers do if v.used && v.role != .Derived do n += 1
	return n
}
