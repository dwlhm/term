package headless

// Terminal_Model: the terminal side of one session, as the program writes it:
// the VT Terminal, and what the program says about itself besides the screen
// (shell marks and command line, cwd, OSC 7501 status, pointer shape,
// notifications, clipboard writes). Pure: the embedder gives it a media
// loader, its clock (terminal_set_clock) and hooks for the marks in stream
// order. A viewer's mirror holds one too; it parses nothing (D1), so only the
// core's model hears the program.

import "base:runtime"
import "core:math"
import "core:strconv"
import "core:strings"
import cursor "../vt/cursor"
import terminal "../vt"
import grid "../vt/grid"
import extension "../vt/extension"
import damage "../vt/damage"

// Model_Hooks: what the model hands its embedder, in stream order; each may be nil.
Model_Hooks :: struct {
	on_osc_133:    proc(user: rawptr, payload: string), // a shell mark (OSC 133, or 633 A-D)
	on_osc_7501:   proc(user: rawptr, status: extension.Program_Status),
	on_e2e_pair:   proc(user: rawptr, public: [extension.E2E_PUBLIC_SIZE]u8), // OSC 8401 pair key, safe signal only
	on_clear:      proc(user: rawptr, mode: int), // CSI 3 J / clear
	on_alt_screen: proc(user: rawptr, enter: bool),
	on_retire_row: proc(user: rawptr, row: ^grid.Row, line: i64), // a row retired to scrollback
	write:         proc(user: rawptr, data: []u8), // bytes the model sends the program (surface notices)
	user:          rawptr,
}

// State_Sink: the session's state machine (FM-2) and command blocks, told
// of each shell mark, program status, cleared scrollback, alternate screen
// and row that scrolls off, after the embedder's hooks (an Engine sets it).
State_Sink :: struct {
	on_osc_133:    proc(user: rawptr, m: ^Terminal_Model, payload: string),
	on_osc_7501:   proc(user: rawptr, m: ^Terminal_Model, status: extension.Program_Status),
	on_clear:      proc(user: rawptr, m: ^Terminal_Model, mode: int),
	on_alt_screen: proc(user: rawptr, m: ^Terminal_Model, enter: bool),
	on_retire_row: proc(user: rawptr, m: ^Terminal_Model, row: ^grid.Row, line: i64),
	user:          rawptr,
}

Terminal_Model :: struct {
	term:                terminal.Terminal,
	hooks:               Model_Hooks,
	state_sink:          State_Sink,
	in_prompt:           bool,
	command_running:     bool,
	command_start_ms:    i64, // the clock (unix ms) at the last 133;C; 0 = none
	shell_cmd_buf:       [SHELL_COMMAND_MAX]u8, // the command line the shell reported (shell.odin)
	shell_cmd_len:       int,
	cwd_buf:             [CWD_MAX]u8, // OSC 7 as sent (a file:// URL); the one source of the cwd
	cwd_len:             int,
	cwd_path_buf:        [CWD_MAX]u8, // scratch for model_cwd_path's decoded path
	pointer_shape_buf:   [POINTER_SHAPE_MAX]u8,
	pointer_shape_len:   int,
	custom_scroll_speed: f32, // OSC 1337 ScrollSpeed; 0 = none
	program_status:      extension.Program_Status,
	osc_7501_ctx:        extension.Osc_7501_Context,
	osc_8401_ctx:        extension.E2E_Pair_Context,
	osc_52_ctx:          extension.Osc_52_Context,
	last_notification:   extension.Terminal_Notification,
	notify_unread:       u32,
}

CWD_MAX           :: 512
POINTER_SHAPE_MAX :: 32

// Model_Size: the grid in cells and the text area in pixels; 0 pixels = a
// default cell of DEFAULT_CELL_W × DEFAULT_CELL_H.
Model_Size :: struct {
	cols, rows:     int,
	xpixel, ypixel: int,
}

DEFAULT_CELL_W :: 10
DEFAULT_CELL_H :: 20

// model_init builds m for session id (0 for a viewer's mirror). m must not
// move afterwards: its Terminal and handlers point into it.
model_init :: proc(m: ^Terminal_Model, size: Model_Size, id: u32, hooks: Model_Hooks, media: extension.Media_Loader, allocator: runtime.Allocator) {
	rows, cols := max(1, size.rows), max(1, size.cols)
	xp := size.xpixel if size.xpixel > 0 else cols * DEFAULT_CELL_W
	yp := size.ypixel if size.ypixel > 0 else rows * DEFAULT_CELL_H
	m.hooks = hooks

	terminal.terminal_init(&m.term, rows, cols, allocator)
	m.term.user_data = rawptr(m)
	m.term.session_id = id
	m.term.on_clear = _on_clear
	m.term.on_alt_screen = _on_alt_screen
	m.term.grid.user_data = rawptr(m)
	m.term.grid.on_retire = _on_retire_row
	m.term.alt_grid.user_data = rawptr(m)
	m.term.alt_grid.on_retire = _on_retire_row
	terminal.terminal_set_cell_size(&m.term, max(1, xp / cols), max(1, yp / rows))

	terminal.terminal_register_osc(&m.term, OSC_CWD, _osc_cwd_handler, rawptr(m))
	terminal.terminal_register_osc(&m.term, OSC_POINTER_SHAPE, _osc_22_handler, rawptr(m))
	terminal.terminal_register_osc(&m.term, OSC_SHELL_MARK, _osc_133_handler, rawptr(m))
	terminal.terminal_register_osc(&m.term, OSC_VSCODE_MARK, _osc_633_handler, rawptr(m))
	terminal.terminal_register_osc(&m.term, OSC_ITERM, _osc_1337_handler, rawptr(m))

	m.osc_7501_ctx = {sink = _osc_7501_sink, user_data = rawptr(m)}
	terminal.terminal_register_osc(&m.term, extension.OSC_PROGRAM_STATUS, extension.osc_7501_handler, rawptr(&m.osc_7501_ctx))
	m.osc_8401_ctx = {sink = _osc_8401_sink, user_data = rawptr(m)}
	terminal.terminal_register_osc(&m.term, extension.OSC_TERM_E2E, extension.osc_8401_handler, rawptr(&m.osc_8401_ctx))

	terminal.terminal_register_extension(&m.term, extension.kitty_graphics_extension_make(allocator))
	terminal.terminal_set_media_loader(&m.term, media)
	for i in 0 ..< m.term.extensions.ext_count {
		e := &m.term.extensions.extensions[i]
		if e.name != extension.KITTY_EXTENSION_NAME || e.user_data == nil do continue
		kstate := (^extension.Kitty_Extension)(e.user_data)
		kstate.responder = _emit_responder
		kstate.cursor_provider = _cursor_provider
		kstate.cell_size_provider = _cell_size_provider
		kstate.grid_size_provider = _grid_size_provider
		kstate.cursor_advancer = _cursor_advancer
		kstate.damage_notifier = _damage_notifier
		kstate.screen_provider = _screen_provider
		break
	}
}

// The OSC numbers the model handles itself (the parser applies the rest).
OSC_CWD           :: 7    // OSC 7: the cwd as a file:// URL
OSC_POINTER_SHAPE :: 22   // xterm: the pointer shape
OSC_SHELL_MARK    :: 133  // semantic prompts (FinalTerm, kitty's options)
OSC_VSCODE_MARK   :: 633  // VS Code shell integration
OSC_ITERM         :: 1337 // iTerm2: ScrollSpeed

model_destroy :: proc(m: ^Terminal_Model) {
	terminal.terminal_destroy(&m.term)
}

// model_take_terminal_events hands what the program sent besides screen
// state (notifications, OSC 52 clipboard writes) to the model's readers.
model_take_terminal_events :: proc(m: ^Terminal_Model) {
	if m == nil || len(m.term.outbox) == 0 do return
	events := make([dynamic]terminal.Terminal_Event, context.temp_allocator)
	terminal.terminal_take_events(&m.term, &events)
	for ev in events {
		switch e in ev {
		case extension.Terminal_Notification: model_notify(m, e)
		case terminal.Clipboard_Write:        model_clipboard_write(m, e.text)
		}
		terminal.terminal_event_free(&m.term, ev)
	}
}

model_notify :: proc(m: ^Terminal_Model, notif: extension.Terminal_Notification) {
	if m == nil do return
	m.last_notification = notif
	if m.notify_unread < max(u32) do m.notify_unread += 1
}

// model_clipboard_write: an OSC 52 write, for the clipboard sink (which
// applies the clipboard guard).
model_clipboard_write :: proc(m: ^Terminal_Model, text: string) {
	if m.osc_52_ctx.sink != nil do _ = m.osc_52_ctx.sink(m.osc_52_ctx.user_data, text)
}

model_take_notification :: proc(m: ^Terminal_Model) -> (notif: extension.Terminal_Notification, ok: bool) {
	if m == nil || m.notify_unread == 0 do return {}, false
	m.notify_unread = 0
	return m.last_notification, true
}

model_set_clipboard_sink :: proc(m: ^Terminal_Model, sink: extension.Osc_52_Clipboard_Sink, user_data: rawptr) {
	if m == nil do return
	m.osc_52_ctx.sink = sink
	m.osc_52_ctx.user_data = user_data
}

model_cwd :: proc(m: ^Terminal_Model) -> string {
	return string(m.cwd_buf[:m.cwd_len]) if m != nil && m.cwd_len > 0 else ""
}

// model_cwd_path returns the filesystem directory path from OSC 7, decoded
// (see osc7_path); "" when the shell named none. The string lives in the
// model until the next call.
model_cwd_path :: proc(m: ^Terminal_Model) -> string {
	if m == nil || m.cwd_len == 0 do return ""
	n := osc7_path(model_cwd(m), m.cwd_path_buf[:])
	return string(m.cwd_path_buf[:n])
}

model_is_in_prompt :: proc(m: ^Terminal_Model) -> bool {
	return m != nil && m.in_prompt
}

model_pointer_shape :: proc(m: ^Terminal_Model) -> string {
	if m == nil || m.pointer_shape_len == 0 do return ""
	return string(m.pointer_shape_buf[:m.pointer_shape_len])
}

model_mouse_cursor :: proc(m: ^Terminal_Model, is_shift_held: bool = false) -> cursor.Mouse_Cursor {
	if m == nil do return .Default
	return terminal.terminal_cursor(&m.term, is_shift_held, model_pointer_shape(m))
}

// osc7_path writes the filesystem path an OSC 7 payload names into out and
// returns its length. A file://host/path URL (RFC 8089) loses its scheme and
// host and is percent-decoded; anything else is taken as a plain path. 0 when
// it names no usable path: no path part, a decoded NUL, or longer than out.
osc7_path :: proc(payload: string, out: []u8) -> int {
	path := payload
	url := strings.has_prefix(path, FILE_URL_SCHEME)
	if url {
		rest := path[len(FILE_URL_SCHEME):]
		slash := strings.index_byte(rest, '/')
		if slash < 0 do return 0
		path = rest[slash:]
	}
	n := 0
	for i := 0; i < len(path); {
		b := path[i]
		i += 1
		if url && b == '%' && i + 2 <= len(path) {
			hi, hi_ok := _hex_value(path[i])
			lo, lo_ok := _hex_value(path[i + 1])
			if hi_ok && lo_ok {
				b = hi << 4 | lo
				i += 2
			}
		}
		if b == 0 || n >= len(out) do return 0
		out[n] = b
		n += 1
	}
	return n
}

FILE_URL_SCHEME :: "file://"

@(private = "file")
_hex_value :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0'..='9': return c - '0', true
	case 'a'..='f': return c - 'a' + 10, true
	case 'A'..='F': return c - 'A' + 10, true
	}
	return 0, false
}

@(private = "file")
_emit_responder :: proc(term: rawptr, response: []u8) -> bool {
	return terminal.terminal_emit_response(term, response)
}

@(private = "file")
_on_retire_row :: proc(user_data: rawptr, row: ^grid.Row, line: i64) {
	m := (^Terminal_Model)(user_data)
	if m == nil do return
	if m.hooks.on_retire_row != nil do m.hooks.on_retire_row(m.hooks.user, row, line)
	if m.state_sink.on_retire_row != nil do m.state_sink.on_retire_row(m.state_sink.user, m, row, line)
}

@(private = "file")
_on_clear :: proc(user_data: rawptr, mode: int) {
	m := (^Terminal_Model)(user_data)
	if m == nil do return
	if m.hooks.on_clear != nil do m.hooks.on_clear(m.hooks.user, mode)
	if m.state_sink.on_clear != nil do m.state_sink.on_clear(m.state_sink.user, m, mode)
}

@(private = "file")
_on_alt_screen :: proc(user_data: rawptr, enter: bool) {
	m := (^Terminal_Model)(user_data)
	if m == nil do return
	if m.hooks.on_alt_screen != nil do m.hooks.on_alt_screen(m.hooks.user, enter)
	if m.state_sink.on_alt_screen != nil do m.state_sink.on_alt_screen(m.state_sink.user, m, enter)
}

@(private = "file")
_cursor_provider :: proc(term_ptr: rawptr) -> (int, int) {
	if term_ptr == nil do return 0, 0
	t := (^terminal.Terminal)(term_ptr)
	return t.parser.cursor.row, t.parser.cursor.col
}

@(private = "file")
_cell_size_provider :: proc(term_ptr: rawptr) -> (int, int) {
	if term_ptr == nil do return 0, 0
	t := (^terminal.Terminal)(term_ptr)
	return t.parser.cell_w, t.parser.cell_h
}

@(private = "file")
_grid_size_provider :: proc(term_ptr: rawptr) -> (int, int) {
	if term_ptr == nil do return 0, 0
	t := (^terminal.Terminal)(term_ptr)
	return t.cols, t.rows
}

@(private = "file")
_cursor_advancer :: proc(term_ptr: rawptr, cols, rows: int) {
	if term_ptr == nil do return
	terminal.terminal_advance_cursor_for_image((^terminal.Terminal)(term_ptr), cols, rows)
}

@(private = "file")
_damage_notifier :: proc(term_ptr: rawptr, start_row, row_count: int) {
	if term_ptr == nil do return
	t := (^terminal.Terminal)(term_ptr)
	for r := start_row; r < start_row + row_count && r < t.rows; r += 1 {
		if r >= 0 do damage.damage_mark_row(&t.damage, r)
	}
}

@(private = "file")
_screen_provider :: proc(term_ptr: rawptr) -> extension.Kitty_Screen {
	if term_ptr == nil do return .Primary
	t := (^terminal.Terminal)(term_ptr)
	return .Alternate if terminal.terminal_in_alt_screen(t) else .Primary
}

@(private = "file")
_osc_cwd_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	m := (^Terminal_Model)(user_data)
	if m == nil do return false
	m.cwd_len = min(len(payload), len(m.cwd_buf))
	copy(m.cwd_buf[:m.cwd_len], payload[:m.cwd_len])
	return true
}

@(private = "file")
_osc_7501_sink :: proc(user_data: rawptr, status: extension.Program_Status) -> bool {
	m := (^Terminal_Model)(user_data)
	if m == nil do return false
	m.program_status = status
	if m.hooks.on_osc_7501 != nil do m.hooks.on_osc_7501(m.hooks.user, status)
	if m.state_sink.on_osc_7501 != nil do m.state_sink.on_osc_7501(m.state_sink.user, m, status)
	return true
}

@(private = "file")
_osc_8401_sink :: proc(user_data: rawptr, public: [extension.E2E_PUBLIC_SIZE]u8) {
	m := (^Terminal_Model)(user_data)
	if m == nil || m.hooks.on_e2e_pair == nil do return
	m.hooks.on_e2e_pair(m.hooks.user, public)
}

@(private = "file")
_osc_22_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	m := (^Terminal_Model)(user_data)
	if m == nil do return false
	m.pointer_shape_len = min(len(payload), len(m.pointer_shape_buf))
	copy(m.pointer_shape_buf[:m.pointer_shape_len], payload[:m.pointer_shape_len])
	return true
}

// SCROLL_SPEED_KEY: iTerm2's OSC 1337 key for the wheel speed of a pane.
SCROLL_SPEED_KEY :: "ScrollSpeed="

@(private = "file")
_osc_1337_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	m := (^Terminal_Model)(user_data)
	if m == nil || !strings.has_prefix(payload, SCROLL_SPEED_KEY) do return false
	// The program in the pane names it: a NaN or infinite speed is ignored.
	val, ok := strconv.parse_f32(payload[len(SCROLL_SPEED_KEY):])
	if !ok || math.is_nan(val) || math.is_inf(val) do return false
	m.custom_scroll_speed = val if val > 0.0 else 0.0
	return true
}
