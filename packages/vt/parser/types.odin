package terminal_parser

import "base:runtime"
import cell "../cell"
import damage "../damage"
import egc "../egc"
import grid "../grid"

Parser_State :: enum u8 {
	Ground,
	Escape,
	Esc_Charset,
	Esc_Intermediate, // ESC I…I F other than a charset designation (ECMA-35 13.2)
	Dcs_String,
	Esc_In_Dcs,
	Apc_String,
	Esc_In_Apc,
	Csi_Entry,
	Csi_Param,
	Osc_String,
	Esc_In_Osc,
}

Cursor_Shape :: enum u8 {
	Block,
	Beam,
	Underline,
}

Mouse_Tracking_Mode :: enum u8 {
	None,
	X10,          // ?9
	Normal,       // ?1000
	Button_Event, // ?1002
	Any_Event,    // ?1003
}

Mouse_Format :: enum u8 {
	X10,       // Default legacy 1-byte encoding
	Sgr,       // ?1006
	Sgr_Pixel, // ?1016
	Utf8,      // ?1005: X10 bytes, positions of 95 and more as two-byte UTF-8
	Urxvt,     // ?1015: CSI Cb;Cx;Cy M, all decimal
}

// mouse_format_of: the format a coordinate mode (?1005/?1006/?1015/?1016) sets.
mouse_format_of :: proc "contextless" (mode: int) -> Mouse_Format {
	switch mode {
	case 1005: return .Utf8
	case 1006: return .Sgr
	case 1015: return .Urxvt
	case 1016: return .Sgr_Pixel
	}
	return .X10
}

Prompt_State :: enum u8 {
	None,
	Prompt,    // OSC 133;A / 133;P: shell is drawing prompt
	Input,     // OSC 133;B: shell is at prompt waiting for / editing command input
	Executing, // OSC 133;C: shell is executing command
}

// Prompt_Marks: where the shell's current prompt is and what it asked of its
// primary OSC 133;A (kitty's click_events).
Prompt_Marks :: struct {
	click:    u8,   // 0 none, 1 clicks with absolute y, 2 with y relative to the prompt
	has_line: bool,
	line:     i64,  // grid line (grid.scrolled + row) where the primary prompt starts
	has_sec:  bool,
	sec_line: i64,  // ... where its latest secondary prompt (k=s, k=c) starts
}

Cmd_Output :: struct {
	started:   bool, // 133;C seen
	ended:     bool, // 133;D seen after it
	head_lost: bool, // its first lines left the scrollback before a resize
	start:     i64,
	end:      i64,
	end_col:  int,
}

Cursor :: struct {
	row:          int,
	col:          int,
	active_fg:    u8,
	active_bg:    u8,
	active_style: cell.Style_Flags,
	active_flags: cell.Cell_Flags,
	underline_style: cell.Underline_Style, // SGR 4:n shape for newly written cells
	direct_color: cell.Direct_Color,
	visible:      bool,
	pending_wrap: bool,
	shape:        Cursor_Shape,
	blinking:     bool,
}

// Saved_Cursor is what DECSC saves and DECRC restores (VT510 DECSC: cursor
// position, SGR attributes, character sets in GL, wrap flag, DECOM, pending
// SS2/SS3). As in xterm (cursor.c CursorSave2/CursorRestore) the wrap flag is
// the last-column flag, not DECAWM: xterm's restore mask DECSC_FLAGS is
// ATTRIBUTES|ORIGIN|PROTECTED. The zero value is "nothing saved", which DECRC
// treats as SAVED_CURSOR_POWER_ON (VT510 DECRC).
Saved_Cursor :: struct {
	saved:           bool, // a DECSC (ESC 7, CSI s, ?1048 h, ?1049 h) ran since power-on/DECSTR
	row:             int,
	col:             int,
	pending_wrap:    bool,
	origin_mode:     bool,
	fg:              u8,
	bg:              u8,
	style:           cell.Style_Flags,
	flags:           cell.Cell_Flags,
	underline_style: cell.Underline_Style,
	direct_color:    cell.Direct_Color,
	charsets:        [4]u8,
	gl:              u8,
	gl_single:       u8,
}

// SAVED_CURSOR_POWER_ON is what DECRC restores when nothing was saved (VT510
// DECRC): home, DECOM reset, all attributes off, ASCII mapped into GL.
SAVED_CURSOR_POWER_ON :: Saved_Cursor{
	fg       = 7,
	charsets = {CHARSET_ASCII, CHARSET_ASCII, CHARSET_ASCII, CHARSET_ASCII},
}

// ALTERNATE_SCROLL_DEFAULT: ?1007 (xterm alternateScroll) is set at power-on,
// as in Ghostty, so the wheel scrolls less, vim and man on the alternate
// screen; a program turns it off with ?1007 l. xterm's resource defaults to
// false.
ALTERNATE_SCROLL_DEFAULT :: true

MAX_CSI_PARAMS      :: 16
// OSC payloads (clipboard OSC 52, OSC 8 hyperlinks, shell integration) are
// allowed to grow well past a single cell row, but never without a ceiling.
MAX_OSC_BUFFER      :: 1 * 1024 * 1024

// TERM_VERSION is Term's version: what `term --version` prints and what the
// terminal reports to programs (XTVERSION). The git tag is its only source:
// make passes -define:TERM_VERSION from scripts/resolve_version.py.
TERM_VERSION :: #config(TERM_VERSION, "0.0.0-dev")
MAX_APC_BUFFER      :: 16777216
MAX_DCS_BUFFER      :: 16777216
// RESPONSE_INIT_CAP: the reply buffer's first capacity; it grows (and keeps
// what it grew to) up to RESPONSE_MAX_BYTES. Past that a reply is dropped
// whole and counted (responses_dropped), never cut.
RESPONSE_INIT_CAP  :: 1024
RESPONSE_MAX_BYTES :: 1 << 20

// Osc_Terminator is how an OSC string ended. xterm answers a query with the
// terminator the query used (ctlseqs: "when returning information, uses the
// same terminator used in a query"). C1 ST (0x9C) is not recognised.
Osc_Terminator :: enum u8 {
	ST,  // ESC \
	BEL, // 0x07
}

// osc_terminator_bytes is the byte sequence a reply ends with for t.
osc_terminator_bytes :: proc(t: Osc_Terminator) -> string {
	switch t {
	case .BEL: return "\x07"
	case .ST:  return "\x1b\\"
	}
	return "\x1b\\"
}

// Osc_Callback receives a finished OSC. terminator is the bytes the query
// ended with ("\x07" or "\x1b\\"): a reply to it must end the same way.
Osc_Callback    :: #type proc(user_data: rawptr, osc_id: int, payload: string, terminator: string) -> bool
Csi_Callback    :: #type proc(user_data: rawptr, cmd: rune, params: []int) -> bool
Apc_Callback    :: #type proc(user_data: rawptr, payload: []u8) -> bool
Dcs_Callback    :: #type proc(user_data: rawptr, payload: []u8) -> bool
// Clear_Callback reports an erase; mode is one of the CLEAR_* below.
Clear_Callback  :: #type proc(user_data: rawptr, mode: int)

CLEAR_SCREEN   :: 2 // ED 2: the visible screen
CLEAR_HISTORY  :: 3 // ED 3 (xterm "Erase Saved Lines"): the scrollback only, the screen stays
CLEAR_SURFACES :: 4 // DECSTR / RIS: the OSC 8400 surfaces go
CLEAR_ALL      :: 5 // RIS: the screen and the scrollback
// Alt_Screen_Callback is raised when the alternate screen buffer is entered or
// left. `mode` carries the original DEC private mode number (47/1047/1049).
Alt_Screen_Callback :: #type proc(user_data: rawptr, enter: bool, mode: int)
Scroll_Callback :: #type proc(user_data: rawptr, n: int, top, bottom: int)
Bell_Callback   :: #type proc(user_data: rawptr)

// ASYNC_REPLY_MAX: pending asynchronous query replies (e.g. OSC 52 clipboard
// read) held in stream order behind synchronous replies (V6).
ASYNC_REPLY_MAX :: 16

Async_Reply_Slot :: struct {
	used:      bool,
	id:        u64,
	pos:       int, // byte offset in response_buf where this reply sits
	ready:     bool,
	reply_buf: []u8, // nil = cancelled/denied; owned by allocator
	reply_off: int,
	allocator: runtime.Allocator,
}

Parser :: struct {
	state:            Parser_State,
	cursor:           Cursor,
	scroll_top:       int,
	scroll_bottom:    int,
	scroll_left:      int,
	scroll_right:     int,
	declrmm:          bool, // DECLRMM (?69) - Left and Right Margin Mode

	csi_params:       [MAX_CSI_PARAMS]int,
	// csi_sep[i] is the byte that terminated parameter i (';' or ':'), 0 when it
	// was the last parameter. Needed to tell `38;2;r;g;b` from `38:2:cs:r:g:b`.
	csi_sep:          [MAX_CSI_PARAMS]u8,
	csi_count:        int,
	csi_prefix:       u8, // e.g. '?'
	csi_intermediate: u8, // e.g. ' ' (0x20) for DECSCUSR

	// ISO-2022 character sets mapped onto GL, plus any pending one-shot shift.
	charsets:         [4]u8,
	gl:               u8,
	gl_single:        u8, // 2 = SS2 pending, 3 = SS3 pending, 0 = none
	esc_charset_slot: u8,
	esc_intermediate: u8, // Esc_Intermediate: its first intermediate byte; 0xFF when there were several

	in_alt_screen:    bool,
	// One saved cursor per screen, like xterm's screen->sc[screen->whichBuf]:
	// [0] main, [1] alternate. parser_saved_cursor picks the active one.
	saved_cursors:    [2]Saved_Cursor,
	saw_osc133:       bool,
	prompt_state:     Prompt_State,
	prompt:           Prompt_Marks,
	has_cmd_exit:     bool,
	last_cmd_exit:    i32,
	cmd_seq:          u32, // commands finished (OSC 133;D), for edge waits
	// Where the last command's output lies (OSC 133;C to 133;D) as grid lines
	// (grid.scrolled + row); terminal_cmd_output reads it.
	cmd_out:          Cmd_Output,
	sync_output:      bool, // (?2026) synchronized update: hold presentation
	// OSC 8 hyperlink currently in effect for newly written cells.
	active_link:      u16,
	// Kitty keyboard protocol: a small stack of progressive-enhancement flags.
	// The top of the stack is what key encoding must honour.
	kbd_flags:        [16]u8,
	kbd_depth:        u8,
	// The main screen's stack while the alternate screen is shown (each
	// screen keeps its own; parser_kitty_keyboard_screen swaps them).
	kbd_main_flags:   [16]u8,
	kbd_main_depth:   u8,
	// xterm modifyOtherKeys (CSI > 4 ; Pv m): 0 off, 1 or 2. Kitty flags,
	// when set, take precedence over it.
	modify_other_keys: u8,
	tab_stops:        [256]bool,
	last_print:       rune,
	cursor_key_mode:  bool, // DECCKM (?1)
	keypad_app:       bool, // DECKPAM (ESC =) / DECKPNM (ESC >)
	insert_mode:      bool, // IRM (SM/RM 4): printing shifts the line right
	origin_mode:      bool, // DECOM (?6) - Origin Mode
	autowrap:         bool, // DECAWM (?7) - Auto-wrap Mode
	bracketed_paste:       bool, // Bracketed Paste (?2004)
	alternate_scroll_mode: bool, // Alternate Scroll (?1007), ALTERNATE_SCROLL_DEFAULT at power-on
	mouse_mode:            Mouse_Tracking_Mode,
	mouse_format:     Mouse_Format,
	report_focus:     bool, // Focus In/Out (?1004)
	reverse_video:    bool, // DECSCNM (?5): the screen shown with default fg and bg swapped
	// Colour palette update notifications (contour): ?2031 set = report the
	// theme's dark/light (CSI ? 997 ; 1|2 n) when the theme changes. The
	// theme's light is kept by its owner (terminal_set_theme) across resets.
	color_scheme_reports: bool,
	color_scheme_light:   bool,
	// Sixel modes, read by the decoder when an image arrives. Both are zero at
	// power-on and after RIS, as in xterm: DECSDM reset, private registers on.
	sixel_display_mode:   bool, // DECSDM (?80) set: no sixel scrolling, image at 0,0, cursor stays
	sixel_shared_colors:  bool, // ?1070 reset: the colour registers persist across images
	in_band_resize:       bool, // ?2048: report the text area size (CSI 48 … t) on every change

	osc_buf:          [dynamic]u8,
	osc_overflow:     bool,

	apc_buf:          [dynamic]u8,
	apc_overflow:     bool,

	dcs_buf:          [dynamic]u8,
	dcs_overflow:     bool,
	dcs_discard:      bool, // the string is a PM or SOS: read to its end, never dispatched

	response_buf:     [dynamic]u8, // replies the embedder has not drained, in query order
	response_off:     int,         // bytes of response_buf already drained
	responses_dropped: u64,        // whole replies past RESPONSE_MAX_BYTES
	async_replies:    [ASYNC_REPLY_MAX]Async_Reply_Slot,
	async_reply_count: int,

	utf8_state:       u8,
	utf8_len:         u8,
	utf8_buf:         [4]u8,

	egc_pool:         ^egc.Egc_Pool,
	active_grid:      ^grid.Grid,
	active_damage:    ^damage.Damage_Tracker,
	// stop: set by the owner from a callback when this parser may have moved or
	// stopped being the target; parser_parse_bytes returns at once without
	// touching the parser again. nil = never stops early.
	stop:             ^bool,

	on_osc:           Osc_Callback,
	on_csi:           Csi_Callback,
	on_apc:           Apc_Callback,
	on_dcs:           Dcs_Callback,
	on_clear:         Clear_Callback,
	on_scroll:        Scroll_Callback,
	on_alt_screen:    Alt_Screen_Callback,
	on_bell:          Bell_Callback,
	cell_w:           int,
	cell_h:           int,
	user_data:        rawptr,
}
