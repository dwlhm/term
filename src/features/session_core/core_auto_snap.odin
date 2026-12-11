package feature_session_core

// MSG_SNAPSHOT: the parsed screen of a session for automation — rows as style
// runs, cursor, modes, shell (OSC 133) and program (OSC 7501) state. No side
// effects: it never resizes, scrolls or focuses the session.

import terminal "../../../packages/vt"
import extension "../../../packages/vt/extension"
import grid "../../../packages/vt/grid"
import parser "../../../packages/vt/parser"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import ssb "../../../packages/state_sync/build"
import hl "../../../packages/headless"
import codec "../../../packages/ipc/codec"

core_viewer_snapshot :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Snapshot_Request
	if !ipc.request_decode(req, &m, proto.dec_snapshot_req) do return
	s := _target(c, req, m.id, false)
	if s == nil do return
	if s.stitch != nil && s.stitch.active {
		core_viewer_fail(c, req, .Busy, "a read is scrolling this session")
		return
	}
	// A screen that does not fit with its history is sent with less of it.
	history := min(int(m.history), proto.SNAPSHOT_HISTORY_MAX)
	for {
		w := codec.wire_writer(c.msg)
		_snap_write(c, s, &w, m.since, history)
		if w.ok {
			ipc.reply(&c.srv, req^, codec.wire_bytes_written(&w))
			return
		}
		if history == 0 {
			core_viewer_fail(c, req, .Bad_Request, "the screen does not fit in one snapshot")
			return
		}
		history /= 2
	}
}

@(private)
_snap_write :: proc(c: ^Core, s: ^Core_Session, w: ^codec.Wire_Writer, since: i64, history: int) {
	t := &s.sess.term
	g := &t.grid
	first := -g.history_count
	if since >= 0 do first = max(first, int(since - g.scrolled))
	from := max(first, -history)

	head := _snap_head(s)
	head.history_truncated = from > first
	proto.enc_snapshot_head(w, head)
	clear(&c.snap_links)
	codec.ww_u32(w, u32(max(0, -from)))
	for row in from ..< 0 do _snap_row(c, t, w, row)
	codec.ww_u32(w, u32(g.row_count))
	for row in 0 ..< g.row_count do _snap_row(c, t, w, row)
	codec.ww_u32(w, u32(len(c.snap_links)))
	for id in c.snap_links {
		proto.enc_snap_link(w, {id, extension.hyperlinks_uri(&t.hyperlinks, id)})
	}
}

@(private = "file")
_snap_head :: proc(s: ^Core_Session) -> proto.Snapshot {
	sess := s.sess
	t := &sess.term
	p := &t.parser
	st := &sess.program_status
	shape, blinking, visible := terminal.terminal_cursor_style(t)
	process := hl.session_process_name(sess)
	if len(process) == 0 do process = extension.program_status_app(st)
	out_start, out_end := _snap_output(p)
	return {
		id = s.id, gen = s.gen,
		cols = u16(t.grid.col_count), rows = u16(t.grid.row_count), top_line = t.grid.scrolled,
		cursor_row = u16(p.cursor.row), cursor_col = u16(p.cursor.col), cursor_shape = u8(shape),
		cursor_visible = visible, cursor_blinking = blinking,
		alt_screen = p.in_alt_screen, app_cursor = p.cursor_key_mode,
		bracketed_paste = p.bracketed_paste, report_focus = p.report_focus, sync_output = p.sync_output,
		kitty_flags = terminal.terminal_kitty_keyboard_flags(t),
		mouse_mode = u8(p.mouse_mode), mouse_format = u8(p.mouse_format),
		prompt_state = proto.Prompt_State(p.prompt_state),
		has_cmd_exit = p.has_cmd_exit, cmd_exit_code = p.last_cmd_exit, cmd_seq = p.cmd_seq,
		output_start = out_start, output_end = out_end,
		exited = s.exited, exit_code = s.exit.code,
		status_state = u8(st.state), status_app = extension.program_status_app(st),
		status_kind = string(st.kind_buf[:st.kind_len]), status_msg = extension.program_status_msg(st),
		title = string(t.title_buf[:t.title_len]),
		process = process,
		input_gen = s.input_gen,
		prompt_gen = s.prompt_gen,
		status_gen = s.status_gen,
		state = wire_state(s.sm.state),
		source = wire_source(s.sm.source),
		suspect = s.sm.suspect,
		finish_seq = s.sm.finish_seq,
		finish_status = wire_finish(s.sm.last_finish_status),
		has_finish_code = s.sm.has_finish_code,
		finish_code = s.sm.last_finish_code,
	}
}

// _snap_row encodes one row as style runs, from the same extraction frames use
// (state_sync/build, SS39).
@(private = "file")
_snap_row :: proc(c: ^Core, t: ^terminal.Terminal, w: ^codec.Wire_Writer, row: int) {
	g := &t.grid
	gr := grid.grid_get_row(g, row)
	if gr == nil do return
	ssb.row_runs(t, gr, &c.snap_cells, &c.text)
	clear(&c.snap_runs)
	for run in c.snap_cells {
		append(&c.snap_runs, proto.Snap_Run{cells = run.cells, style = _snap_style(run), text = string(c.text[run.start:run.end])})
		if run.link != 0 do _snap_note_link(c, run.link)
	}
	proto.enc_snap_row(w, g.scrolled + i64(row), gr.wrap, gr.is_prompt, c.snap_runs[:])
}

@(private = "file")
_snap_style :: proc(run: ssb.Cell_Run) -> proto.Snap_Style {
	st := run.style
	return {
		fg = ssb.palette_index(st.fg, 7), bg = ssb.palette_index(st.bg, 0),
		has_fg_rgb = st.fg.kind == .Rgb, has_bg_rgb = st.bg.kind == .Rgb,
		fg_rgb = st.fg.rgb, bg_rgb = st.bg.rgb,
		style = transmute(u8)st.flags,
		underline = u8(st.underline),
		link = run.link,
	}
}

@(private = "file")
_snap_note_link :: proc(c: ^Core, id: u16) {
	for known in c.snap_links do if known == id do return
	append(&c.snap_links, id)
}

// _snap_output: the last command's output lines on the main screen.
@(private = "file")
_snap_output :: proc(p: ^parser.Parser) -> (start, end: i64) {
	o := &p.cmd_out
	if !o.started || p.in_alt_screen do return -1, -1
	if !o.ended do return o.start, -1
	return o.start, o.end + (1 if o.end_col > 0 else 0)
}
