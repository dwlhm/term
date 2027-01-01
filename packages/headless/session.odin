package headless

// Session: one session as headless keeps it: its terminal model, the
// process facts its holder reports, how its program ended, its state
// (FM-2), the screen generations a reader waits on, the element refs it
// handed out, the client that leases its input, and the command it was
// started with. A viewer's mirror holds
// one too, filled from the core's rows.

import "base:runtime"
import proto "../session_wire"
import vt_ext "../vt/extension"

// COMMAND_MAX: the command a session runs, as a row carries it.
COMMAND_MAX :: proto.ROW_COMMAND_MAX

// PROCESS_NAME_MAX: the foreground process name as the holder reports it.
PROCESS_NAME_MAX :: 64

// LOGIN_PROCESS: what the foreground is while a login shell starts.
LOGIN_PROCESS :: "login"

Process_Info :: struct {
	pid:       i32,
	pgid:      i32,
	name_buf:  [PROCESS_NAME_MAX]u8,
	name_len:  int,
	cwd_buf:   [CWD_MAX]u8,
	cwd_len:   int,
}

// Element_Ref: an @eN handed out for an element, kept by role and label so
// the same element keeps its number across reads (spec 4.6). A session keeps
// at most ELEMENT_REFS_MAX: past that, the one not seen on a screen for the
// longest is forgotten (its number is never handed out again).
Element_Ref :: struct {
	id:   u32,
	role: u8,
	text: string, // owned (the session's allocator)
	seen: u64,    // the screen generation it was last on
}

// ELEMENT_REFS_MAX: the refs one session keeps (law H5); more than the
// elements one screen shows in practice.
ELEMENT_REFS_MAX :: 1024

Session :: struct {
	using model:       Terminal_Model,
	info:              Process_Info,
	exit:              Maybe(proto.Exit_Msg), // set once, when its program ended
	sm:                Session_SM,
	gen:               u64, // screen generation: +1 per output or resize
	input_gen:         u64, // gen when input last went in
	prompt_gen:        u64, // gen when an OSC 133 prompt last appeared
	status_gen:        u64, // gen when the OSC 7501 status last changed
	output_ns:         i64, // when its program last printed (or the session began): a settle's clock
	last_prompt_state: proto.Prompt_State, // the OSC 133 state the last edges were read at
	last_cmd_seq:      u32,
	last_status:       vt_ext.Program_State, // the OSC 7501 state last seen
	status_moved:      bool, // a report changed it since status_gen was stamped (it may be back by the chunk's end)
	refs:              [dynamic]Element_Ref,
	lease:             Lease, // a client holding its input (lease.odin)
	next_ref:          u32, // the next @eN (0 = none handed out yet: starts at 1)
	command_buf:       [COMMAND_MAX]u8,
	command_len:       int,
	replaying:         bool, // output already answered (an adopted tail): its finishes are not told again
	block:             Command_Block, // the open command block (block.odin; an Engine's sessions only)
	attaches:          [ATTACH_MAX]Attach, // the clients that show it (attach.odin)
	size:              proto.Size_Msg, // what its size leader asked for last, applied
	name_buf:          [SESSION_NAME_MAX]u8, // its name (row.odin): empty names may repeat
	name_len:          int,
	started_unix:      i64, // when its program started (wall clock, s); 0 = not known
	last_sigint_ns:    i64, // the last interrupt a client sent (signal.odin)
	input_room:        Maybe(int), // bytes the program's input path takes now (nil = no bound); the embedder sets it
	settle_due_ns:     i64,  // FM-2 SettleToPrompt deadline (S-L1); 0 = none
}

// session_init: a session with a model of size, in its first state (FM-2
// Init); its refs live in allocator.
session_init :: proc(s: ^Session, size: Model_Size, id: u32, hooks: Model_Hooks, media: vt_ext.Media_Loader, allocator: runtime.Allocator) {
	model_init(&s.model, size, id, hooks, media, allocator)
	s.sm = sm_init()
	s.refs = make([dynamic]Element_Ref, allocator)
	s.lease.held = make([dynamic]u8, allocator)
}

session_destroy :: proc(s: ^Session) {
	for r in s.refs do delete(r.text, s.refs.allocator)
	delete(s.refs)
	delete(s.lease.held)
	block_destroy(&s.block)
	model_destroy(&s.model)
}

session_exited :: proc(s: ^Session) -> bool {
	return s != nil && s.exit != nil
}

// session_exit_code: its program's exit code (0 while it runs).
session_exit_code :: proc(s: ^Session) -> int {
	if e, ok := s.exit.?; ok do return int(e.code)
	return 0
}

session_set_info :: proc(s: ^Session, pid, pgid: i32, name, cwd: string) {
	if s == nil do return
	s.info.pid, s.info.pgid = pid, pgid
	s.info.name_len = copy(s.info.name_buf[:], name)
	s.info.cwd_len = copy(s.info.cwd_buf[:], cwd)
}

session_process_name :: proc(s: ^Session) -> string {
	return string(s.info.name_buf[:s.info.name_len]) if s != nil else ""
}

session_process_cwd :: proc(s: ^Session) -> string {
	return string(s.info.cwd_buf[:s.info.cwd_len]) if s != nil else ""
}

session_set_command :: proc(s: ^Session, cmd: string) {
	if s == nil do return
	s.command_len = copy(s.command_buf[:], cmd)
}

session_command :: proc(s: ^Session) -> string {
	return string(s.command_buf[:s.command_len]) if s != nil else ""
}

// session_is_running_job: the program says it works or waits (OSC 7501),
// the shell says a command runs (OSC 133), or, when neither says, the
// foreground is neither a shell nor login.
session_is_running_job :: proc(s: ^Session) -> bool {
	if s == nil do return false
	#partial switch s.program_status.state {
	case .Working, .Blocked: return true
	case .Done, .Error:      return false
	}
	if s.command_running do return true
	if s.in_prompt do return false
	fg_name := session_process_name(s)
	return len(fg_name) > 0 && fg_name != LOGIN_PROCESS && !is_shell_process(fg_name)
}

// session_is_working: s's program is at work, as a spinner claims. Narrower than Running in
// state, which any program but a shell is: an editor left open runs, but does not work. What the
// program says comes first, its progress (OSC 9;4) and then its status (OSC 7501: source, or
// what s itself has read). One that says nothing counts unless it has the whole screen.
session_is_working :: proc(s: ^Session, state: proto.Session_State, source: proto.State_Source) -> bool {
	if s == nil || state == .Exit do return false
	if state == .Blocked do return false // it waits for the person
	switch s.term.progress.state {
	case .Normal, .Indeterminate: return true
	case .Error, .Paused:         return false
	case .None:
	}
	if state != .Running do return false
	return s.program_status.state == .Working || source == .Osc7501 || !s.term.parser.in_alt_screen
}
