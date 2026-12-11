package feature_session

import "core:sys/posix"
import "base:runtime"
import proto "../../../packages/session_wire"
import terminal "../../../packages/vt"
import extension "../../../packages/vt/extension"
import vt_media "../../../packages/vt_media"
import cell "../../../packages/vt/cell"
import damage "../../../packages/vt/damage"
import hl "../../../packages/headless"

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
	using model:     hl.Terminal_Model, // the terminal and what the program says (packages/headless)
	command_buf:     [proto.ROW_COMMAND_MAX]u8,
	command_len:     int,
	scroll_offset:   int,
	scroll_accum:    f32,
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

session_create :: proc(size: proto.Size_Msg, id: u32, link: Session_Link, hooks: hl.Model_Hooks = {}, allocator: runtime.Allocator = context.allocator) -> ^Terminal_Session {
	rows, cols := int(size.rows), int(size.cols)
	xp, yp := int(size.xpixel), int(size.ypixel)

	sess := new(Terminal_Session, allocator)
	sess.link = link
	sess.inbox.ring.buf = make([]u8, SESSION_INBOX_BYTES, allocator)
	sess.info.alive = true
	sess.allocator = allocator
	sess.scroll_offset = 0

	hl.model_init(&sess.model, {cols = cols, rows = rows, xpixel = xp, ypixel = yp}, id, hooks, vt_media.loader(), allocator)

	return sess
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
	hl.model_destroy(sess)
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
		hl.model_take_terminal_events(sess)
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

