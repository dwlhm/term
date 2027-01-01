package session_wire

// Message catalog for both of term's links. Every payload is encoded with
// the Wire_Writer/Wire_Reader of packages/ipc; decoded strings are views
// into the frame payload. Kinds 0..2 are the transport's own.

// Every link starts with HELLO from the connecting side, answered by HELLO.
MSG_HELLO :: u8(10)

// core → holder (channel = session id unless noted)
MSG_SPAWN      :: u8(20) // Spawn_Msg
MSG_INPUT      :: u8(21) // raw bytes for the program
MSG_RESIZE     :: u8(22) // Size_Msg
MSG_SIGNAL     :: u8(23) // i32 signal number, for the foreground process group
MSG_RELEASE    :: u8(24) // forget the session (hang up leftovers)
MSG_GOODBYE    :: u8(25) // channel 0, u8 Goodbye
MSG_PROC_QUERY :: u8(26) // foreground process info please
MSG_DRAIN      :: u8(27) // channel 0: take no new sessions, exit when empty

// holder → core
MSG_WELCOME      :: u8(40) // channel 0, Welcome_Msg header + Held_Session per session
MSG_TAIL         :: u8(41) // the session's recent raw output (≤ HOLDER_TAIL_BYTES)
MSG_OUTPUT       :: u8(42) // raw program output
MSG_SPAWNED      :: u8(43) // u32 pid + i64 started_unix
MSG_SPAWN_FAILED :: u8(44) // reason text
MSG_EXITED       :: u8(45) // Exit_Msg
MSG_BYE          :: u8(46) // channel 0: last frame before the holder lets go
MSG_PROC_INFO    :: u8(47) // Proc_Info_Msg
MSG_INPUT_TAKEN  :: u8(48) // u32 bytes that left the input queue (written, or dropped once nobody reads the tty) since the last report; a holder whose WELCOME is 3 or later sends it

// HOLDER_INPUT_BYTES: what a holder's input queue holds per session; a
// core that hears MSG_INPUT_TAKEN never has more than this in flight.
HOLDER_INPUT_BYTES :: 1 << 20

// viewer/cli → core, channel 0. On the wire every channel 0 frame starts
// with u32 req (packages/ipc adds and strips it); the layouts below follow it.
MSG_LIST   :: u8(60) // → MSG_SESSIONS
MSG_CREATE :: u8(61) // Create_Request → MSG_ATTACHED (attached with the caps it asked for; none: created only, channel 0) | MSG_FAIL
MSG_KILL   :: u8(62) // u32 id → MSG_OK | MSG_FAIL
MSG_ATTACH :: u8(63) // Attach_Msg → MSG_ATTACHED | MSG_FAIL; detach = CLOSE on the attach channel
MSG_SHUTDOWN :: u8(64) // channel 0, no body → MSG_OK
MSG_OBSERVE :: u8(65) // Observe_Request → MSG_OBSERVE_RESULT | MSG_FAIL
MSG_READ   :: u8(66) // Read_Request → MSG_TEXT (plain screen text) | MSG_FAIL
MSG_SEND   :: u8(67) // Send_Request → MSG_OK | MSG_FAIL
MSG_SESSION_SIGNAL :: u8(68) // Signal_Request (foreground group) → MSG_OK | MSG_FAIL
MSG_SESSION_SIZE   :: u8(69) // Size_Request (only while no window shows it) → MSG_OK | MSG_FAIL
MSG_WATCH          :: u8(77) // Watch_Request → MSG_WATCH_RESULT | MSG_FAIL

// viewer → core, on an attach channel (typing is MSG_V_EVENT: semantic input, D7)
MSG_V_RESIZE :: u8(71) // Size_Msg (pixels too: the core's Terminal answers size queries)
MSG_V_FRAME_ACK :: u8(111) // state_sync attach: u64 seq of the frame the viewer applied
MSG_V_EVENT     :: u8(112) // state_sync attach: one semantic input (state_sync/wire encode_input)
MSG_V_HISTORY_REQ :: u8(113) // state_sync attach: i64 from, i64 to: send history lines [from, to) in frames
MSG_V_IMAGE_REQ   :: u8(114) // state_sync attach: u64 pixel hashes the viewer lacks (≤ IMAGE_REQ_MAX)
MSG_V_IMAGE_FD    :: u8(115) // core → viewer fd message (Image_Shm): u64 hash, u32 size + a read-only shm fd
MSG_V_THEME       :: u8(129) // Theme (enc_theme): the colours this viewer draws where a program set none
IMAGE_REQ_MAX     :: 32

// core → viewer/cli
MSG_SESSIONS :: u8(80) // u32 count + Session_Row each
MSG_ATTACHED :: u8(82) // u32 id, u32 channel; the first paint follows as DATA
MSG_EVENT    :: u8(83) // Session_Row of a session that changed (added, state, title, exited)
MSG_FAIL     :: u8(84) // u32 req + u8 Fail_Code + reason text
MSG_OK       :: u8(85)
MSG_REMOVED  :: u8(86) // u32 id: the session is gone
MSG_TEXT     :: u8(87) // UTF-8 text (MSG_READ)
MSG_OBSERVE_RESULT :: u8(88) // Observe_Result
MSG_FINISH         :: u8(89) // Finish_Event notice (running|blocked → prompt)
MSG_WATCH_RESULT   :: u8(90) // Watch_Result

// Derived: a layer-3 tier the core started (history); it never keeps the core alive.
Stream_Role :: enum u8 { Core = 1, Holder, Viewer, Cli, Derived }

Goodbye :: enum u8 { Handover = 1, Shutdown }

// Fail_Code: term's FAIL codes. Bad_Request, Busy and Timeout are the IPC
// package's shared codes (ipc.FAIL_*); 6 is its handshake's alone.
// Unsupported: the program did not ask for that input (mouse reports, a key it has no encoding for).
Fail_Code :: enum u8 { Not_Found = 1, Exited = 2, Bad_Request = 3, Spawn_Failed = 4, Busy = 5, Timeout = 7, Unsupported = 8, Forbidden = 9, Name_Taken = 10 }

Hello_Msg :: struct {
	version: u32,
	role:    Stream_Role,
	caps:    u64,
	build:   string,
}

STREAM_MAX_ARGV :: 64
STREAM_MAX_ENV  :: 256

Spawn_Msg :: struct {
	name:       string,
	argv:       [STREAM_MAX_ARGV]string,
	argc:       int,
	env:        [STREAM_MAX_ENV]string,
	envc:       int,
	cwd:        string,
	using size: Size_Msg,
}

Size_Msg :: struct {
	cols, rows, xpixel, ypixel: u16,
}

Exit_Msg :: struct {
	code:     i32,
	signal:   i32,
	signaled: bool,
}

Proc_Info_Msg :: struct {
	pgid: i32,
	name: string,
	cwd:  string,
}

Held_Session :: struct {
	id:           u32,
	pid:          u32,
	started_unix: i64,
	size:         Size_Msg,
	exited:       bool,
	exit:         Exit_Msg,
}

Welcome_Msg :: struct {
	version:  u32,
	instance: u64, // random per holder process
	pid:      u32,
	build:    string,
	previous: u8, // 0 none, 1 handover, 2 crash
	crashes:  u32, // core links that ended in a crash in the last 5 minutes
	count:    u32, // Held_Session records follow in the same payload
}

Attach_Msg :: struct {
	id:      u32,
	size:    Size_Msg,
	observe: bool,
	// caps: state_sync.Caps the viewer wants. STATE_SYNC: ATTACHED carries the
	// granted set and DATA carries length-prefixed state_sync frames.
	// RAW_STREAM alone: a read-only attach (observe) whose DATA is the
	// program's bytes as they came (Q4). Neither: the attach is refused.
	caps:    u64,
	// budget_min/max: state_sync.History_Budget in bytes (tail fields after
	// caps; 0 = the core's default).
	budget_min, budget_max: u64,
	// model: the state_sync model version the viewer speaks (packed like a
	// transport version); a state-sync attach of an incompatible one fails.
	model: u32,
}

Session_State :: enum u8 { Prompt = 1, Running, Blocked, Exit, Idle }

State_Source :: enum u8 { Pgrp = 1, Osc133, Osc7501, Exit }

Finish_Status :: enum u8 { None = 0, Ok = 1, Error = 2 }

Finish_Event :: struct {
	id:        u32,
	seq:       u32,
	has_code:  bool,
	exit_code: i32,
	status:    Finish_Status,
}

// Byte range of elapsed_s + quiet_s inside an encoded Session_Row (skipped by row hash).
ROW_CLOCK_OFF :: 13 // id(4) state(1) source(1) suspect(1) active(1) attached(1) pid(4)
ROW_CLOCK_END :: 21 // + elapsed_s(4) quiet_s(4)

Session_Row :: struct {
	id:              u32,
	state:           Session_State,
	source:          State_Source,
	suspect:         bool,
	active:          bool, // Running or Blocked (quit asks before killing it)
	attached:        bool,
	pid:             u32,
	elapsed_s:       u32,
	quiet_s:         u32, // seconds since its program last printed
	exit_code:       i32,
	cols:            u16,
	rows:            u16,
	cmd_seq:         u32, // count of 133;D command completions
	last_cmd_exit:   i32,
	has_cmd_exit:    bool,
	finish_seq:      u32,
	finish_status:   Finish_Status,
	has_finish_code: bool,
	finish_code:     i32,
	name:            string,
	process:         string,
	command:         string,
	cwd:             string,
	title:           string,
	status:          string, // OSC 7501 message
	app:             string, // OSC 7501 app that owns the report
	kind:            string, // OSC 7501 blocked kind
	controller:      string, // the automation that holds its lease ("" = none)
	controller_pass: bool,   // its lease passes a person's input through (a handoff)
	working:         bool,   // its program is at work, not merely open (an editor left open is Running)
}

Prompt_State :: enum u8 { None = 0, Prompt = 1, Input = 2, Executing = 3 }

Observe_Result :: struct {
	row:           Session_Row,
	cols:          u16,
	rows:          u16,
	is_alt:        bool,
	prompt_state:  Prompt_State,
	has_cmd_exit:  bool,
	cmd_exit_code: i32,
	cmd_seq:       u32, // commands finished so far: `watch --since` baseline
	text:          string,
}

// Watch_Event: what a WATCH waits for. Prompt, Executing: shell edges (OSC
// 133). Exit: the program ended. Blocked, Idle: the session's state (FM-2)
// became that; a watch on them answers at once when the session already is.
Watch_Event :: enum u8 {
	Prompt    = 0,
	Executing = 1,
	Exit      = 2,
	Blocked   = 3, // since 0.18.0
	Idle      = 4, // since 0.18.0
}
Watch_Event_Flags :: distinct bit_set[Watch_Event; u8]

// WATCH_EVENTS: every event a watch may name.
WATCH_EVENTS :: Watch_Event_Flags{.Prompt, .Executing, .Exit, .Blocked, .Idle}

Watch_Request :: struct {
	id:             u32,
	events:         Watch_Event_Flags,
	timeout_ms:     u32,
	has_since:      bool, // Prompt: answer at once when cmd_seq > since and the shell is at a prompt
	since:          u32,
}

Watch_Result :: struct {
	id:           u32,
	event:        Watch_Event,
	exit_code:    i32,
	prompt_state: Prompt_State,
	cmd_seq:      u32,
}
