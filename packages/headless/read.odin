package headless

// Reads of a session (READ, SNAPSHOT, ELEMENTS): what its screen and its
// last command show, as text, as the parsed screen, or as UI elements. A
// read changes nothing but the element refs it hands out (law H1).

import "base:runtime"
import "core:fmt"
import "core:strings"
import terminal "../vt"
import extension "../vt/extension"
import grid "../vt/grid"
import parser "../vt/parser"
import ssb "../state_sync/build"
import proto "../session_wire"
import el "elements"

Read_Error :: enum u8 {
	None,
	No_Marks,   // the shell does not mark commands (OSC 133)
	No_Command, // no command has run yet
}

// What a text read appends: lines lost above the output, and how the
// command or the program ended.
READ_TRUNCATED :: "[truncated %d lines]\n"
READ_RUNNING   :: "[running]\n"
READ_EXIT      :: "[exit %d]\n"
READ_EXITED    :: "[exited %d]\n"

// read_screen writes the screen and up to history lines above it as text;
// an exited session's ends with how its program ended.
read_screen :: proc(s: ^Session, b: ^strings.Builder, history: int) {
	terminal.terminal_text(&s.term, b, history)
	_end_exited(s, b)
}

// read_last writes the last command's output (OSC 133 C..D), up to the
// cursor while it runs, and how it ended.
read_last :: proc(s: ^Session, b: ^strings.Builder) -> Read_Error {
	p := &s.term.parser
	if !p.saw_osc133 do return .No_Marks
	if !p.cmd_out.started do return .No_Command
	to_cursor := !p.cmd_out.ended
	start := len(b.buf)
	_, head_lost := terminal.terminal_cmd_output(&s.term, b, to_cursor)
	if head_lost {
		g := &s.term.grid
		if truncated := -g.history_count - int(p.cmd_out.start - g.scrolled); truncated > 0 {
			output := strings.clone(string(b.buf[start:]), context.temp_allocator)
			resize(&b.buf, start)
			fmt.sbprintf(b, READ_TRUNCATED, truncated)
			strings.write_string(b, output)
		}
	}
	_end_line(b)
	if to_cursor {
		strings.write_string(b, READ_RUNNING)
	} else {
		fmt.sbprintf(b, READ_EXIT, p.last_cmd_exit if p.has_cmd_exit else 0)
	}
	return .None
}

// snapshot: the parsed screen and up to history lines above it (only those
// at or after line since, when since >= 0), all in allocator.
snapshot :: proc(s: ^Session, since: i64, history: int, allocator: runtime.Allocator) -> proto.Snapshot {
	g := &s.term.grid
	first := -g.history_count
	if since >= 0 do first = max(first, int(since - g.scrolled))
	from := max(first, -history)
	r := _Rows{
		cells = make([dynamic]ssb.Cell_Run, allocator),
		text  = make([dynamic]u8, allocator),
		links = make([dynamic]proto.Snap_Link, allocator),
		allocator = allocator,
	}
	snap := _snapshot_head(s)
	snap.history_truncated = from > first
	snap.history = _rows(s, &r, from, 0)
	snap.screen = _rows(s, &r, 0, g.row_count)
	snap.links = r.links[:]
	return snap
}

// elements: the UI elements its screen shows, inferred from its snapshot.
elements :: proc(s: ^Session, allocator: runtime.Allocator) -> []el.Element {
	snap := snapshot(s, -1, 0, allocator)
	screen := el.screen_build(snap, allocator)
	return el.screen_elements(&screen, allocator)
}

// element_refs numbers each element (@eN): one already handed out for its
// role and label keeps its number, a new one takes the next and is kept;
// past ELEMENT_REFS_MAX the ref seen longest ago is forgotten (law H5).
element_refs :: proc(s: ^Session, elements: []el.Element, allocator: runtime.Allocator) -> []u32 {
	if s.next_ref == 0 do s.next_ref = 1
	ids := make([]u32, len(elements), allocator)
	for e, i in elements {
		label := e.name if len(e.name) > 0 else e.text
		for &r in s.refs do if r.role == u8(e.role) && r.text == label {
			ids[i], r.seen = r.id, s.gen
			break
		}
		if ids[i] != 0 do continue
		if len(s.refs) >= ELEMENT_REFS_MAX do _forget_stalest_ref(s)
		ids[i] = s.next_ref
		s.next_ref += 1
		append(&s.refs, Element_Ref{id = ids[i], role = u8(e.role), text = strings.clone(label, s.refs.allocator), seen = s.gen})
	}
	return ids
}

// _forget_stalest_ref drops the ref seen on a screen longest ago.
@(private = "file")
_forget_stalest_ref :: proc(s: ^Session) {
	stalest := 0
	for r, i in s.refs do if r.seen < s.refs[stalest].seen do stalest = i
	delete(s.refs[stalest].text, s.refs.allocator)
	unordered_remove(&s.refs, stalest)
}

element_ref :: proc(s: ^Session, id: u32) -> ^Element_Ref {
	for &r in s.refs do if r.id == id do return &r
	return nil
}

@(private = "file")
_end_line :: proc(b: ^strings.Builder) {
	if len(b.buf) > 0 && b.buf[len(b.buf) - 1] != '\n' do strings.write_byte(b, '\n')
}

@(private = "file")
_end_exited :: proc(s: ^Session, b: ^strings.Builder) {
	if !session_exited(s) do return
	_end_line(b)
	fmt.sbprintf(b, READ_EXITED, session_exit_code(s))
}

@(private = "file")
_snapshot_head :: proc(s: ^Session) -> proto.Snapshot {
	t := &s.term
	p := &t.parser
	st := &s.program_status
	shape, blinking, visible := terminal.terminal_cursor_style(t)
	process := session_process_name(s)
	if len(process) == 0 do process = extension.program_status_app(st)
	out_start, out_end := _output_lines(p)
	return {
		id = t.session_id, gen = s.gen,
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
		exited = session_exited(s), exit_code = i32(session_exit_code(s)),
		status_state = u8(st.state), status_app = extension.program_status_app(st),
		status_kind = string(st.kind_buf[:st.kind_len]), status_msg = extension.program_status_msg(st),
		title = string(t.title_buf[:t.title_len]),
		process = process,
		input_gen = s.input_gen,
		prompt_gen = s.prompt_gen,
		status_gen = s.status_gen,
		state = s.sm.state,
		source = s.sm.source,
		suspect = s.sm.suspect,
		finish_seq = s.sm.finish_seq,
		finish_status = s.sm.last_finish_status,
		has_finish_code = s.sm.has_finish_code,
		finish_code = s.sm.last_finish_code,
	}
}

// _Rows: what building a snapshot's rows reuses (one row's runs and text)
// and gathers (the links its runs refer to).
@(private = "file")
_Rows :: struct {
	cells:     [dynamic]ssb.Cell_Run,
	text:      [dynamic]u8,
	links:     [dynamic]proto.Snap_Link,
	allocator: runtime.Allocator,
}

// _rows: grid rows [from, to) as style runs, from the same extraction frames
// use (state_sync/build, SS39).
@(private = "file")
_rows :: proc(s: ^Session, r: ^_Rows, from, to: int) -> []proto.Snap_Row {
	t := &s.term
	g := &t.grid
	rows := make([dynamic]proto.Snap_Row, 0, max(0, to - from), r.allocator)
	for row in from ..< to {
		gr := grid.grid_get_row(g, row)
		if gr == nil do continue
		ssb.row_runs(t, gr, &r.cells, &r.text)
		text := strings.clone(string(r.text[:]), r.allocator)
		runs := make([]proto.Snap_Run, len(r.cells), r.allocator)
		for c, i in r.cells {
			runs[i] = {cells = c.cells, style = _style(c), text = text[c.start:c.end]}
			if c.link != 0 do _note_link(t, r, c.link)
		}
		append(&rows, proto.Snap_Row{line = g.scrolled + i64(row), wrap = gr.wrap, prompt = gr.is_prompt, runs = runs})
	}
	return rows[:]
}

@(private = "file")
_style :: proc(run: ssb.Cell_Run) -> proto.Snap_Style {
	st := run.style
	return {
		fg = ssb.palette_index(st.fg, proto.SNAP_DEFAULT_FG), bg = ssb.palette_index(st.bg, proto.SNAP_DEFAULT_BG),
		has_fg_rgb = st.fg.kind == .Rgb, has_bg_rgb = st.bg.kind == .Rgb,
		fg_rgb = st.fg.rgb, bg_rgb = st.bg.rgb,
		style = transmute(u8)st.flags,
		underline = u8(st.underline),
		link = run.link,
	}
}

@(private = "file")
_note_link :: proc(t: ^terminal.Terminal, r: ^_Rows, id: u16) {
	for l in r.links do if l.id == id do return
	append(&r.links, proto.Snap_Link{id, strings.clone(extension.hyperlinks_uri(&t.hyperlinks, id), r.allocator)})
}

// _output_lines: the last command's output lines on the main screen.
@(private = "file")
_output_lines :: proc(p: ^parser.Parser) -> (start, end: i64) {
	o := &p.cmd_out
	if !o.started || p.in_alt_screen do return -1, -1
	if !o.ended do return o.start, -1
	return o.start, o.end + (1 if o.end_col > 0 else 0)
}
