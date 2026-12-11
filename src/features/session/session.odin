package feature_session

import "core:sys/posix"
import "base:runtime"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:time"
import cursor "../../../packages/vt/cursor"
import proto "../../../packages/session_wire"
import terminal "../../../packages/vt"
import grid "../../../packages/vt/grid"
import extension "../../../packages/vt/extension"
import vt_media "../../../packages/vt_media"
import cell "../../../packages/vt/cell"
import damage "../../../packages/vt/damage"

Osc_52_Clipboard_Sink :: extension.Osc_52_Clipboard_Sink

Session_Config :: struct {
	shell:  string,
	argv:   []string,
	cwd:    string,
	rows:   int,
	cols:   int,
	xpixel: int,
	ypixel: int,
}

// session_config_size clamps a config's geometry the way the Terminal uses it.
session_config_size :: proc(config: Session_Config) -> proto.Size_Msg {
	rows := max(1, config.rows if config.rows > 0 else 24)
	cols := max(1, config.cols if config.cols > 0 else 80)
	xp := config.xpixel if config.xpixel > 0 else cols * 10
	yp := config.ypixel if config.ypixel > 0 else rows * 20
	return {cols = u16(cols), rows = u16(rows), xpixel = u16(xp), ypixel = u16(yp)}
}

Terminal_Session :: struct {
	link:            Session_Link,
	inbox:           Session_Inbox,
	sync:            ^Session_Sync, // nil = the link delivers PTY bytes for term to parse
	pixel_requests_paused: bool, // hidden viewer: drain frames, do not ask the core for pixels
	info:            Session_Info,
	term:            terminal.Terminal,
	in_prompt:       bool,
	command_running: bool,
	command_buf:     [proto.ROW_COMMAND_MAX]u8,
	command_len:     int,
	shell_cmd_buf:   [SHELL_COMMAND_MAX]u8, // the command line the shell reported (session_shell.odin)
	shell_cmd_len:   int,
	scroll_offset:   int,
	cwd_buf:         [512]u8, // OSC 7 as sent (a file:// URL); the one source of the cwd
	cwd_len:         int,
	cwd_path_buf:    [512]u8, // scratch for session_get_cwd_path's decoded path
	pointer_shape_buf: [32]u8,
	pointer_shape_len: int,
	custom_scroll_speed: f32,
	scroll_accum:        f32,
	program_status:      extension.Program_Status,
	osc_7501_ctx:        extension.Osc_7501_Context,
	osc_8401_ctx:        extension.E2E_Pair_Context,
	last_notification:   extension.Terminal_Notification,
	notify_unread:       u32,
	command_start_time:  time.Time,
	osc_52_ctx:          extension.Osc_52_Context,
	controller:          Session_Controller, // a program holding its lease
	core:                Session_Core_View,  // last Session_Row status from the session core
	core_seen_seq:       u32,                // finish_seq already seen in an active tab
	allocator:       runtime.Allocator,
}

// Session_Core_View mirrors the core's Session_Row status fields for a viewer session.
Session_Core_View :: struct {
	has:             bool,
	state:           proto.Session_State,
	finish_seq:      u32,
	finish_status:   proto.Finish_Status,
	has_finish_code: bool,
	finish_code:     i32,
}

session_set_core_view :: proc(sess: ^Terminal_Session, row: proto.Session_Row) -> (changed: bool) {
	if sess == nil do return false
	next := Session_Core_View{
		has             = true,
		state           = row.state,
		finish_seq      = row.finish_seq,
		finish_status   = row.finish_status,
		has_finish_code = row.has_finish_code,
		finish_code     = row.finish_code,
	}
	// What finished before this viewer showed the session is not news.
	if !sess.core.has do sess.core_seen_seq = row.finish_seq
	changed = sess.core != next
	sess.core = next
	return
}

// Session_Controller: the automation that holds a session's input, as the core
// reports it in session rows.
Session_Controller :: struct {
	name_buf: [64]u8,
	name_len: int,
	pass:     bool, // it waits for a person to type (a handoff)
}

session_set_controller :: proc(sess: ^Terminal_Session, name: string, pass: bool) -> (changed: bool) {
	if sess == nil do return false
	c := &sess.controller
	n := min(len(name), len(c.name_buf))
	changed = string(c.name_buf[:c.name_len]) != name[:n] || c.pass != pass
	copy(c.name_buf[:], name[:n])
	c.name_len, c.pass = n, pass
	return
}

session_controller :: proc(sess: ^Terminal_Session) -> (name: string, pass: bool) {
	if sess == nil do return "", false
	return string(sess.controller.name_buf[:sess.controller.name_len]), sess.controller.pass
}

_session_emit_responder :: proc(term: rawptr, response: []u8) -> bool {
	return terminal.terminal_emit_response(term, response)
}

@(private = "file")
_session_on_retire_row :: proc(user_data: rawptr, row: ^grid.Row, line: i64) {
	sess := (^Terminal_Session)(user_data)
	if sess != nil && sess.link.on_retire_row != nil {
		sess.link.on_retire_row(sess.link.user, row, line)
	}
}

@(private = "file")
_session_on_clear :: proc(user_data: rawptr, mode: int) {
	sess := (^Terminal_Session)(user_data)
	if sess != nil && sess.link.on_clear != nil {
		sess.link.on_clear(sess.link.user, mode)
	}
}

@(private = "file")
_session_on_alt_screen :: proc(user_data: rawptr, enter: bool) {
	sess := (^Terminal_Session)(user_data)
	if sess != nil && sess.link.on_alt_screen != nil {
		sess.link.on_alt_screen(sess.link.user, enter)
	}
}

_session_cursor_provider :: proc(term_ptr: rawptr) -> (int, int) {
	if term_ptr == nil do return 0, 0
	t := (^terminal.Terminal)(term_ptr)
	return t.parser.cursor.row, t.parser.cursor.col
}

_session_cell_size_provider :: proc(term_ptr: rawptr) -> (int, int) {
	if term_ptr == nil do return 0, 0
	t := (^terminal.Terminal)(term_ptr)
	return t.parser.cell_w, t.parser.cell_h
}

_session_grid_size_provider :: proc(term_ptr: rawptr) -> (int, int) {
	if term_ptr == nil do return 0, 0
	t := (^terminal.Terminal)(term_ptr)
	return t.cols, t.rows
}

_session_cursor_advancer :: proc(term_ptr: rawptr, cols, rows: int) {
	if term_ptr == nil do return
	t := (^terminal.Terminal)(term_ptr)
	terminal.terminal_advance_cursor_for_image(t, cols, rows)
}

_session_damage_notifier :: proc(term_ptr: rawptr, start_row, row_count: int) {
	if term_ptr == nil do return
	t := (^terminal.Terminal)(term_ptr)
	for r := start_row; r < start_row + row_count && r < t.rows; r += 1 {
		if r >= 0 do damage.damage_mark_row(&t.damage, r)
	}
}

_session_screen_provider :: proc(term_ptr: rawptr) -> extension.Kitty_Screen {
	if term_ptr == nil do return .Primary
	t := (^terminal.Terminal)(term_ptr)
	return .Alternate if terminal.terminal_in_alt_screen(t) else .Primary
}

_osc_cwd_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	sess := (^Terminal_Session)(user_data)
	if sess == nil do return false
	sess.cwd_len = min(len(payload), len(sess.cwd_buf))
	copy(sess.cwd_buf[:sess.cwd_len], payload[:sess.cwd_len])
	return true
}

// osc7_path writes the filesystem path an OSC 7 payload names into out and
// returns its length. A file://host/path URL (RFC 8089) loses its scheme and
// host and is percent-decoded; anything else is taken as a plain path. 0 when
// it names no usable path: no path part, a decoded NUL, or longer than out.
osc7_path :: proc(payload: string, out: []u8) -> int {
	path := payload
	url := strings.has_prefix(path, "file://")
	if url {
		rest := path[len("file://"):]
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

@(private = "file")
_hex_value :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0'..='9': return c - '0', true
	case 'a'..='f': return c - 'a' + 10, true
	case 'A'..='F': return c - 'A' + 10, true
	}
	return 0, false
}

_osc_7501_sink :: proc(user_data: rawptr, status: extension.Program_Status) -> bool {
	sess := (^Terminal_Session)(user_data)
	if sess == nil do return false
	sess.program_status = status
	if sess.link.on_osc_7501 != nil do sess.link.on_osc_7501(sess.link.user, status)
	return true
}

_osc_8401_sink :: proc(user_data: rawptr, public: [extension.E2E_PUBLIC_SIZE]u8) {
	sess := (^Terminal_Session)(user_data)
	if sess == nil || sess.link.on_e2e_pair == nil do return
	sess.link.on_e2e_pair(sess.link.user, public)
}

// session_take_terminal_events hands what the program sent besides screen
// state (notifications, OSC 52 clipboard writes) to this session's UI.
session_take_terminal_events :: proc(sess: ^Terminal_Session) {
	if sess == nil || len(sess.term.outbox) == 0 do return
	events := make([dynamic]terminal.Terminal_Event, context.temp_allocator)
	terminal.terminal_take_events(&sess.term, &events)
	for ev in events {
		switch e in ev {
		case extension.Terminal_Notification: session_notify(sess, e)
		case terminal.Clipboard_Write:        session_clipboard_write(sess, e.text)
		}
		terminal.terminal_event_free(&sess.term, ev)
	}
}

session_notify :: proc(sess: ^Terminal_Session, notif: extension.Terminal_Notification) {
	if sess == nil do return
	sess.last_notification = notif
	if sess.notify_unread < max(u32) {
		sess.notify_unread += 1
	}
}

// session_clipboard_write: an OSC 52 write, for the UI's clipboard sink
// (which applies the clipboard guard).
session_clipboard_write :: proc(sess: ^Terminal_Session, text: string) {
	if sess.osc_52_ctx.sink != nil do _ = sess.osc_52_ctx.sink(sess.osc_52_ctx.user_data, text)
}

session_take_notification :: proc(sess: ^Terminal_Session) -> (notif: extension.Terminal_Notification, ok: bool) {
	if sess == nil || sess.notify_unread == 0 do return {}, false
	sess.notify_unread = 0
	return sess.last_notification, true
}

_osc_22_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	sess := (^Terminal_Session)(user_data)
	if sess == nil do return false
	sess.pointer_shape_len = min(len(payload), len(sess.pointer_shape_buf))
	copy(sess.pointer_shape_buf[:sess.pointer_shape_len], payload[:sess.pointer_shape_len])
	return true
}

_osc_1337_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	sess := (^Terminal_Session)(user_data)
	if sess == nil || len(payload) == 0 do return false

	prefix := "ScrollSpeed="
	if strings.has_prefix(payload, prefix) {
		val_str := payload[len(prefix):]
		// The program in the pane names it: a NaN or infinite speed is ignored.
		val, ok := strconv.parse_f32(val_str)
		if ok && !math.is_nan(val) && !math.is_inf(val) {
			sess.custom_scroll_speed = val if val > 0.0 else 0.0
			return true
		}
	}
	return false
}

// session_create builds the Terminal side of session id (the core id; a viewer mirror passes 0). The program runs
// behind link (the caller already asked for it to be spawned).
session_create :: proc(size: proto.Size_Msg, id: u32, link: Session_Link, allocator: runtime.Allocator = context.allocator) -> ^Terminal_Session {
	rows, cols := max(1, int(size.rows)), max(1, int(size.cols))
	xp, yp := int(size.xpixel) if size.xpixel > 0 else cols * 10, int(size.ypixel) if size.ypixel > 0 else rows * 20

	sess := new(Terminal_Session, allocator)
	sess.link = link
	sess.inbox.ring.buf = make([]u8, SESSION_INBOX_BYTES, allocator)
	sess.info.alive = true
	sess.allocator = allocator
	sess.scroll_offset = 0

	terminal.terminal_init(&sess.term, rows, cols, allocator)
	sess.term.user_data = rawptr(sess)
	sess.term.session_id = id
	sess.term.on_clear = _session_on_clear
	sess.term.on_alt_screen = _session_on_alt_screen
	sess.term.grid.user_data = rawptr(sess)
	sess.term.grid.on_retire = _session_on_retire_row
	sess.term.alt_grid.user_data = rawptr(sess)
	sess.term.alt_grid.on_retire = _session_on_retire_row
	if cols > 0 && rows > 0 {
		terminal.terminal_set_cell_size(&sess.term, max(1, xp / cols), max(1, yp / rows))
	}

	terminal.terminal_register_osc(&sess.term, 7, _osc_cwd_handler, rawptr(sess))
	terminal.terminal_register_osc(&sess.term, 22, _osc_22_handler, rawptr(sess))
	terminal.terminal_register_osc(&sess.term, 133, _osc_133_handler, rawptr(sess))
	terminal.terminal_register_osc(&sess.term, 633, _osc_633_handler, rawptr(sess))
	terminal.terminal_register_osc(&sess.term, 1337, _osc_1337_handler, rawptr(sess))

	sess.osc_7501_ctx = extension.Osc_7501_Context{
		sink      = _osc_7501_sink,
		user_data = rawptr(sess),
	}
	terminal.terminal_register_osc(&sess.term, extension.OSC_PROGRAM_STATUS, extension.osc_7501_handler, rawptr(&sess.osc_7501_ctx))

	sess.osc_8401_ctx = extension.E2E_Pair_Context{
		sink      = _osc_8401_sink,
		user_data = rawptr(sess),
	}
	terminal.terminal_register_osc(&sess.term, extension.OSC_TERM_E2E, extension.osc_8401_handler, rawptr(&sess.osc_8401_ctx))



	kitty_ext := extension.kitty_graphics_extension_make(allocator)
	terminal.terminal_register_extension(&sess.term, kitty_ext)
	terminal.terminal_set_media_loader(&sess.term, vt_media.loader())
	for i in 0..<sess.term.extensions.ext_count {
		e := &sess.term.extensions.extensions[i]
		if e.name == "kitty_graphics" && e.user_data != nil {
			kstate := (^extension.Kitty_Extension)(e.user_data)
			kstate.responder = _session_emit_responder
			kstate.cursor_provider = _session_cursor_provider
			kstate.cell_size_provider = _session_cell_size_provider
			kstate.grid_size_provider = _session_grid_size_provider
			kstate.cursor_advancer = _session_cursor_advancer
			kstate.damage_notifier = _session_damage_notifier
			kstate.screen_provider = _session_screen_provider
			break
		}
	}

	return sess
}

session_program_status :: proc(sess: ^Terminal_Session) -> ^extension.Program_Status {
	if sess == nil do return nil
	return &sess.program_status
}

session_is_running_job :: proc(sess: ^Terminal_Session) -> bool {
	if sess == nil do return false

	if sess.program_status.state == .Working || sess.program_status.state == .Blocked {
		return true
	}
	if sess.program_status.state == .Done || sess.program_status.state == .Error {
		return false
	}

	if sess.command_running do return true
	if sess.in_prompt do return false

	fg_name := session_process_name(sess)
	return len(fg_name) > 0 && fg_name != "login" && !session_is_shell_process(fg_name)
}

session_destroy :: proc(sess: ^Terminal_Session) {
	if sess == nil do return
	_sync_destroy(sess)
	fds: [SESSION_INBOX_FDS]Inbox_Fd
	for in_fd in fds[:_inbox_take_fds(sess, &fds)] do posix.close(in_fd.fd)
	terminal.terminal_destroy(&sess.term)
	delete(sess.inbox.ring.buf, sess.allocator)
	free(sess, sess.allocator)
}

// session_drain feeds what the link delivered into the Terminal and sends
// the Terminal's replies (queries the core left for the viewer) back.
// bytes: output taken from the inbox; shown: what the Terminal shows changed
// (those bytes, or image pixels that arrived without any: state sync).
session_drain :: proc(sess: ^Terminal_Session) -> (bytes: int, shown: bool) {
	if sess == nil do return 0, false
	buf: [65536]u8
	total_drained := 0
	top_before := sess.term.grid.scrolled
	epoch_before := sess.sync.epoch if sess.sync != nil else 0
	for {
		n := _inbox_pop(sess, buf[:])
		if n <= 0 do break
		if sess.sync != nil do _sync_feed(sess, buf[:n]) // a viewer parses nothing (D1)
		session_take_terminal_events(sess)
		total_drained += n
	}
	pixels := _sync_pixels(sess) // after the frames: they say which pixels are needed
	if total_drained > 0 {
		// A view scrolled into history holds its lines while output arrives
		// (xterm scrollTtyOutput false): the offset counts from the bottom, so
		// it grows by the lines output scrolled into history. A new epoch
		// rebuilt the history; the offset is only clamped then.
		if sess.scroll_offset > 0 && sess.sync != nil && sess.sync.epoch == epoch_before {
			if scrolled := sess.term.grid.scrolled - top_before; scrolled > 0 {
				sess.scroll_offset += int(min(scrolled, i64(sess.term.grid.history_count)))
			}
		}
		// ED 3 (a program's `clear`, a history resync) can shrink the history under the view.
		sess.scroll_offset = min(sess.scroll_offset, sess.term.grid.history_count)
		if sess.link.consumed != nil do sess.link.consumed(sess.link.user, total_drained)
	}
	return total_drained, total_drained > 0 || pixels
}

session_write :: proc(sess: ^Terminal_Session, data: []u8) {
	if sess == nil || sess.link.write == nil || len(data) == 0 do return
	sess.link.write(sess.link.user, data)
}

session_write_string :: proc(sess: ^Terminal_Session, s: string) {
	session_write(sess, transmute([]u8)s)
}

session_resize :: proc(sess: ^Terminal_Session, cols, rows: u16, xpixel: u16 = 0, ypixel: u16 = 0) {
	if sess == nil do return
	p := &sess.term.parser
	before := [4]int{sess.term.rows, sess.term.cols, p.cell_h, p.cell_w}
	terminal.terminal_resize(&sess.term, int(rows), int(cols))
	if cols > 0 && xpixel > 0 && rows > 0 && ypixel > 0 {
		terminal.terminal_set_cell_size(&sess.term, int(xpixel / cols), int(ypixel / rows))
	}
	if sess.link.resize != nil {
		sess.link.resize(sess.link.user, {cols = cols, rows = rows, xpixel = xpixel, ypixel = ypixel})
	}
	sess.scroll_offset = clamp(sess.scroll_offset, 0, sess.term.grid.history_count)
	// In-band resize (?2048): the report is queued only now, after the link
	// resized the PTY, so the program reads it at the new size ("The terminal
	// MUST NOT send notifications until the internal resize is complete").
	after := [4]int{sess.term.rows, sess.term.cols, p.cell_h, p.cell_w}
	if p.in_band_resize && after != before {
		terminal.terminal_report_text_area(&sess.term)
	}
}

session_is_alive :: proc(sess: ^Terminal_Session) -> (bool, int) {
	if sess == nil do return false, -1
	return sess.info.alive, sess.info.exit_code
}

session_get_cell :: proc(sess: ^Terminal_Session, row, col: int) -> cell.Semantic_Cell {
	if sess == nil do return cell.CELL_DEFAULT
	return terminal.terminal_get_cell(&sess.term, row, col)
}

session_consume_damage :: proc(sess: ^Terminal_Session) -> damage.Damage_Journal {
	if sess == nil do return damage.Damage_Journal{has_damage = false}
	return terminal.terminal_consume_damage(&sess.term)
}

session_get_title :: proc(sess: ^Terminal_Session) -> string {
	if sess == nil do return ""
	return terminal.terminal_title(&sess.term)
}

session_get_cwd :: proc(sess: ^Terminal_Session) -> string {
	return string(sess.cwd_buf[:sess.cwd_len]) if sess != nil && sess.cwd_len > 0 else ""
}

// session_get_cwd_path returns the filesystem directory path from OSC 7,
// decoded (see osc7_path); "" when the shell named none. The string lives in
// the session until the next call.
session_get_cwd_path :: proc(sess: ^Terminal_Session) -> string {
	if sess == nil || sess.cwd_len == 0 do return ""
	n := osc7_path(session_get_cwd(sess), sess.cwd_path_buf[:])
	return string(sess.cwd_path_buf[:n])
}

session_is_in_prompt :: proc(sess: ^Terminal_Session) -> bool {
	if sess == nil do return false
	return sess.in_prompt
}

session_set_clipboard_sink :: proc(sess: ^Terminal_Session, sink: extension.Osc_52_Clipboard_Sink, user_data: rawptr) {
	if sess == nil do return
	sess.osc_52_ctx.sink = sink
	sess.osc_52_ctx.user_data = user_data
}

session_get_pointer_shape :: proc(sess: ^Terminal_Session) -> string {
	if sess == nil || sess.pointer_shape_len == 0 do return ""
	return string(sess.pointer_shape_buf[:sess.pointer_shape_len])
}

session_get_mouse_cursor :: proc(sess: ^Terminal_Session, is_shift_held: bool = false) -> cursor.Mouse_Cursor {
	if sess == nil do return .Default
	osc_shape := session_get_pointer_shape(sess)
	return terminal.terminal_cursor(&sess.term, is_shift_held, osc_shape)
}
