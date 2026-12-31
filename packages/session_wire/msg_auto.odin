package session_wire

// Payloads of the session automation primitives (MSG_SNAPSHOT, MSG_SETTLE;
// docs/PROTOCOL.md). A snapshot is the parsed screen, never raw PTY bytes: the
// core's parser is the only one.

MSG_SNAPSHOT        :: u8(103) // Snapshot_Request → MSG_SNAPSHOT_RESULT | MSG_FAIL
MSG_SETTLE          :: u8(104) // Settle_Request → MSG_SETTLE_RESULT | MSG_FAIL (Timeout, Not_Found)
MSG_ACT             :: u8(105) // u32 session + u8 Act_Kind + its body → MSG_ACT_RESULT | MSG_FAIL
MSG_SNAPSHOT_RESULT :: u8(92)  // Snapshot
MSG_SETTLE_RESULT   :: u8(93)  // Settle_Result
MSG_ACT_RESULT      :: u8(94)  // Act_Result
MSG_LEASE           :: u8(106) // u32 session + str owner → MSG_OK | MSG_FAIL (Busy: leased)
MSG_LEASE_RELEASE   :: u8(107) // u32 session + bool flush (held input reaches the program) → MSG_OK | MSG_FAIL
MSG_LEASE_MODE      :: u8(108) // u32 session + bool pass (a person's input goes through: a handoff) → MSG_OK | MSG_FAIL
MSG_LEASE_EVENT     :: u8(95)  // Lease_Event, core → the lease owner, whenever it happens
MSG_V_TAKEOVER      :: u8(109) // viewer → core on an attach channel: the person took the session back
MSG_ELEMENTS        :: u8(110) // u32 session → MSG_ELEMENTS_RESULT | MSG_FAIL
MSG_NARROW          :: u8(116) // Narrow_Request → MSG_OK | MSG_FAIL 9 (it would widen): this connection's grant (D15, D21)
MSG_CLIENTS         :: u8(117) // (empty) → MSG_CLIENTS_RESULT: every connected client (local transport only)
MSG_CLIENT_KICK     :: u8(118) // u32 client → MSG_OK | MSG_FAIL 1: drop that client
MSG_CLIENT_DETACH   :: u8(119) // u32 client · u32 session (0 = all) → MSG_OK | MSG_FAIL 1: end its attaches
MSG_CLIENT_REVOKE   :: u8(123) // u32 client → MSG_OK | MSG_FAIL 1: revoke its grant at once
MSG_CLIENTS_RESULT  :: u8(99)  // u32 n + n Client_Row
MSG_ELEMENTS_RESULT :: u8(97)  // u32 n + n Element_Report

SNAPSHOT_HISTORY_MAX :: 10_000 // history lines one snapshot may carry

// Element_Report.state bits.
ELEMENT_FOCUSED  :: u8(1)
ELEMENT_SELECTED :: u8(2)
ELEMENT_CHECKED  :: u8(4)

Element_Report :: struct {
	ref:     u32,
	role:    u8,
	row:     u16,
	col:     u16,
	width:   u16,
	height:  u16,
	state:   u8, // ELEMENT_FOCUSED | ELEMENT_SELECTED | ELEMENT_CHECKED
	name:    string,
	text:    string,
}

// Snapshot_Request: history = at most that many scrollback lines above the
// screen; since >= 0 limits them to lines >= since (a line number is
// grid.scrolled + row, see Snapshot.top_line), so a caller gets only what
// scrolled off after its last snapshot.
Snapshot_Request :: struct {
	id:      u32,
	history: u32,
	since:   i64, // < 0: no lower bound
}

// Snap_Style: one cell's attributes. fg/bg are palette indices
// (SNAP_DEFAULT_FG/BG are also the defaults: a snapshot does not tell them
// apart, though the grid does); rgb wins when has_*_rgb.
// style is the cell.Style_Flag bit set: 0 bold, 1 dim, 2 italic, 3 underline,
// 4 inverse, 5 strike, 6 blink, 7 hidden.
SNAP_DEFAULT_FG :: u8(7)
SNAP_DEFAULT_BG :: u8(0)

Snap_Style :: struct {
	fg, bg:             u8,
	has_fg_rgb:         bool,
	has_bg_rgb:         bool,
	fg_rgb, bg_rgb:     [3]u8,
	style:              u8,
	underline:          u8, // cell.Underline_Style: 0 none … 5 dashed
	link:               u16, // OSC 8 id, a key of Snapshot.links (0 = none)
}

// Snap_Run: cells with one style; a wide character counts 2 cells.
Snap_Run :: struct {
	cells: u16,
	style: Snap_Style,
	text:  string,
}

// Snap_Row: a grid row up to its last cell with content or attributes.
Snap_Row :: struct {
	line:   i64,  // grid line number
	wrap:   bool, // soft-wrapped into the next row
	prompt: bool, // drawn while the shell printed its prompt (OSC 133)
	runs:   []Snap_Run,
}

Snap_Link :: struct {
	id:  u16,
	uri: string,
}

Snapshot :: struct {
	id:           u32,
	gen:          u64, // screen generation: grows with every output or resize
	cols, rows:   u16,
	top_line:     i64, // line number of screen row 0
	cursor_row:   u16,
	cursor_col:   u16,
	cursor_shape: u8, // 0 block, 1 beam, 2 underline
	cursor_visible:  bool,
	cursor_blinking: bool,
	alt_screen:      bool,
	app_cursor:      bool, // DECCKM
	bracketed_paste: bool, // ?2004
	report_focus:    bool, // ?1004
	sync_output:     bool, // ?2026 held
	kitty_flags:     u8,
	mouse_mode:      u8, // 0 none, 1 ?9, 2 ?1000, 3 ?1002, 4 ?1003
	mouse_format:    u8, // 0 X10, 1 SGR ?1006, 2 SGR-pixel ?1016, 3 UTF-8 ?1005, 4 urxvt ?1015
	prompt_state:    Prompt_State,
	has_cmd_exit:    bool,
	cmd_exit_code:   i32,
	cmd_seq:         u32,
	output_start:    i64, // the last command's output (OSC 133;C..D) as lines [start, end);
	output_end:      i64, // -1 start: none (or an alternate screen); -1 end: it still runs
	exited:          bool,
	exit_code:       i32,
	status_state:    u8, // OSC 7501: 0 clear, 1 idle, 2 working, 3 blocked, 4 done, 5 error
	status_app:      string,
	status_kind:     string,
	status_msg:      string,
	title:           string,
	process:         string,
	history_truncated: bool, // more history matched than fit
	input_gen:       u64, // gen when input last went in (ACT, send, window typing)
	prompt_gen:      u64, // gen when OSC 133 prompt last appeared
	status_gen:      u64, // gen when OSC 7501 status last changed
	state:           Session_State,
	source:          State_Source,
	suspect:         bool,
	finish_seq:      u32,
	finish_status:   Finish_Status,
	has_finish_code: bool,
	finish_code:     i32,
	history:         []Snap_Row, // oldest first, ending right above the screen
	screen:          []Snap_Row, // rows 0..rows-1
	links:           []Snap_Link, // every link a run refers to
}

// Settle_Request: answer once the screen generation passed since and the
// program printed nothing for quiet_ms, or at once when the session exited.
Settle_Request :: struct {
	id:         u32,
	since:      u64,
	quiet_ms:   u32,
	timeout_ms: u32, // 0 = no deadline
}

Settle_Result :: struct {
	id:        u32,
	gen:       u64,
	exited:    bool,
	exit_code: i32,
}

// Act_Result: where the session was when the input went in, read in the same
// step that typed it, so nothing the input causes can fall between the two.
Act_Result :: struct {
	id:         u32,
	input_gen:  u64, // the screen generation
	finish_seq: u32, // the last command or turn that had ended
	block_id:   u32, // the last command block that had ended (0 = none)
}

// MSG_ACT: input encoded by the core for the modes the program has asked for
// at that moment. Keys are taps (press, then release when the program reports
// releases). Act_Key.key is a Key, mods its Mods bits (1 Shift, 2 Alt,
// 4 Ctrl, 8 Super, … key.odin).
Act_Kind :: enum u8 {
	Keys  = 1, // u32 n + n Act_Key
	Text  = 2, // bool paste + str
	Mouse = 3, // Act_Mouse
	Batch = 4, // u32 n + n Act_Batch_Item
}

ACT_KEYS_MAX  :: 64
ACT_TEXT_MAX  :: 64 * 1024
ACT_ITEMS_MAX :: 128

Target_Kind :: enum u8 {
	Pos  = 0, // row, col
	Ref  = 1, // ref_id
	Text = 2, // text
}

Act_Target :: struct {
	kind: Target_Kind,
	row:  u16,
	col:  u16,
	ref:  u32,
	text: string,
}

Act_Item_Kind :: enum u8 {
	Keys   = 1,
	Text   = 2,
	Raw    = 3,
	Click  = 4,
	Scroll = 5,
	Drag   = 6,
}

Act_Batch_Item :: struct {
	kind:      Act_Item_Kind,
	n_keys:    int,
	keys:      [ACT_KEYS_MAX]Act_Key,
	paste:     bool,
	text:      string,
	target:    Act_Target,
	to_target: Act_Target,
	button:    u8, // 0 left, 1 right, 2 middle
	double:    bool,
	dir:       u8, // 0 up, 1 down
	count:     u16,
}

Act_Key :: struct {
	key:  Key,
	char: u32, // Key.Char only: printable ASCII
	mods: Mods,
}

Act_Mouse :: struct {
	kind:   u8, // input_encode.Mouse_Kind: 0 press, 1 release, 2 motion, 3 wheel up, 4 wheel down
	button: u8, // 0 left, 1 middle, 2 right, 3 none
	mods:   u8,
	col:    u16, // 1-based cell
	row:    u16,
}

// A lease gives one connection the session's input: everyone else's typing is
// held (or passed through in pass mode) and reported to it, other drivers are
// refused (requests still reach its workers: they are not input). It ends on
// release, when its connection
// closes, on a takeover from a window, or when the session ends.
LEASE_OWNER_MAX :: 64
LEASE_HELD_MAX  :: 64 * 1024 // held input past this is dropped

Lease_Event_Kind :: enum u8 {
	Human    = 1, // a person typed (held unless pass mode)
	Takeover = 2, // a person took the session back in a window: the lease ended
	Exited   = 3, // the program ended: the lease ended
	Removed  = 4, // the session was killed: the lease ended
}

Lease_Event :: struct {
	id:        u32,
	kind:      Lease_Event_Kind,
	interrupt: bool, // Human: ^C or Esc
	held:      u32,  // Human: bytes held so far
	exit_code: i32,  // Exited
	bytes:     string, // Human: what was typed (the program's encoding)
}
