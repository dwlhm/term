package state_sync_build

// The core side of the model: the only code that reads a session's grids to
// make frames and history rows. MSG_SNAPSHOT (term session read) uses the same
// row extraction (rows.odin), so both always describe a row identically (SS39).

import "core:mem"
import ss ".."
import terminal "../../../src/core/terminal"
import extension "../../../src/core/terminal/extension"
import grid "../../../src/core/terminal/grid"
import ie "../../../src/core/terminal/input_encode"

// frame_build fills out with what the client of s lacks, from the frame sent
// before to t's state now, and records it as sent. Frame memory comes from
// allocator (an arena the caller frees once the frame is encoded).
frame_build :: proc(t: ^terminal.Terminal, s: ^ss.Attach_Sync, out: ^ss.Frame, allocator: mem.Allocator) -> ss.Error {
	b := _Builder{t = t, s = s, allocator = allocator}
	_begin(&b)
	if !_rows(&b) {
		// The style table is full: start over in a new epoch with empty tables.
		s.full = true
		b = _Builder{t = t, s = s, allocator = allocator}
		_begin(&b)
		_ = _rows(&b)
	}
	s.last_seq += 1
	out^ = {
		seq = s.last_seq, base_seq = s.last_seq - 1, epoch = s.epoch,
		views = b.views[:], styles = b.styles[:], links = b.links[:],
		cursor = _cursor(t),
	}
	hints := _hints(t)
	if b.epoch_started || hints != s.hints do out.hints = hints
	s.hints, s.cursor = hints, out.cursor
	return .None
}

@(private = "file")
_Builder :: struct {
	t:             ^terminal.Terminal,
	s:             ^ss.Attach_Sync,
	allocator:     mem.Allocator,
	epoch_started: bool,
	views:         [dynamic]ss.Grid_View,
	styles:        [dynamic]ss.Style_Define,
	links:         [dynamic]ss.Link_Define,
	cells:         [dynamic]Cell_Run,
	text:          [dynamic]u8,
}

// _begin starts a new epoch when the client's rows no longer mean the core's:
// first frame, sync_new_epoch, resize/reflow, history cleared, alt screen.
@(private = "file")
_begin :: proc(b: ^_Builder) {
	g, s := &b.t.grid, b.s
	alt := b.t.parser.in_alt_screen
	changed := g.layout_gen != s.layout_gen || alt != s.alt_screen || u16(g.row_count) != s.rows || u16(g.col_count) != s.cols
	if s.full || changed {
		s.epoch += 1
		s.full = false
		ss.sync_forget(s)
		b.epoch_started = true
	}
	s.layout_gen, s.alt_screen = g.layout_gen, alt
	s.rows, s.cols = u16(g.row_count), u16(g.col_count)
	b.views = make([dynamic]ss.Grid_View, 0, 1, b.allocator)
	b.styles = make([dynamic]ss.Style_Define, 0, 8, b.allocator)
	b.links = make([dynamic]ss.Link_Define, 0, 0, b.allocator)
	b.cells = make([dynamic]Cell_Run, 0, 16, b.allocator)
	b.text = make([dynamic]u8, 0, 256, b.allocator)
}

// _rows adds grid 0's view with every visible row the client does not hold;
// false = the style table overflowed.
@(private = "file")
_rows :: proc(b: ^_Builder) -> bool {
	g := &b.t.grid
	view := ss.Grid_View{grid = 0, top_line = g.scrolled, history_count = i64(g.history_count), rows = u16(g.row_count), cols = u16(g.col_count)}
	changed := make([dynamic]ss.Row, 0, 4, b.allocator)
	for row in 0 ..< g.row_count {
		gr := grid.grid_get_row(g, row)
		if gr == nil do continue
		key := ss.Sent_Key{0, g.scrolled + i64(row)}
		if gen, held := b.s.sent[key]; held && gen == u64(gr.generation) do continue
		r, ok := _row(b, gr, key.line)
		if !ok do return false
		append(&changed, r)
		b.s.sent[key] = u64(gr.generation)
	}
	_forget_above(b, g.scrolled)
	view.changed = changed[:]
	append(&b.views, view)
	return true
}

// _forget_above drops lines that scrolled off: the client keeps them as history.
@(private = "file")
_forget_above :: proc(b: ^_Builder, top: ss.Line) {
	gone := make([dynamic]ss.Sent_Key, 0, 4, b.allocator)
	for key in b.s.sent do if key.line < top do append(&gone, key)
	for key in gone do delete_key(&b.s.sent, key)
}

@(private = "file")
_row :: proc(b: ^_Builder, gr: ^grid.Row, line: ss.Line) -> (r: ss.Row, ok: bool) {
	row_runs(b.t, gr, &b.cells, &b.text)
	runs := make([]ss.Run, len(b.cells), b.allocator)
	for c, i in b.cells {
		id := _style_id(b, c.style) or_return
		if c.link != 0 do _define_link(b, c.link)
		runs[i] = {style = id, link = c.link, cells = c.cells, text = string(b.text[c.start:c.end])}
	}
	// Run texts point into b.text: keep this row's bytes, start fresh for the next.
	b.text = make([dynamic]u8, 0, 256, b.allocator)
	r = {line = line, gen = u64(gr.generation), runs = runs}
	if gr.wrap do r.flags += {.Wrap}
	if gr.is_prompt do r.flags += {.Prompt}
	return r, true
}

@(private = "file")
_style_id :: proc(b: ^_Builder, st: ss.Style) -> (u16, bool) {
	if id, held := b.s.styles[st]; held do return id, true
	if len(b.s.styles) >= ss.MAX_STYLES do return 0, false
	id := u16(len(b.s.styles) + 1)
	b.s.styles[st] = id
	append(&b.styles, ss.Style_Define{id = id, style = st})
	return id, true
}

// _define_link sends a link's URI once per epoch; ids are the core's, which it
// never recycles.
@(private = "file")
_define_link :: proc(b: ^_Builder, id: u16) {
	if b.s.links[id] do return
	b.s.links[id] = true
	append(&b.links, ss.Link_Define{id = id, uri = extension.hyperlinks_uri(&b.t.hyperlinks, id)})
}

@(private = "file")
_cursor :: proc(t: ^terminal.Terminal) -> ss.Cursor {
	shape, blink, visible := terminal.terminal_cursor_style(t)
	return {row = u16(t.parser.cursor.row), col = u16(t.parser.cursor.col), shape = shape, blink = blink, visible = visible}
}

@(private = "file")
_hints :: proc(t: ^terminal.Terminal) -> ss.Ui_Hints {
	p := &t.parser
	modes := ss.Input_Modes{
		key = {app_cursor = p.cursor_key_mode, kitty_flags = terminal.terminal_kitty_keyboard_flags(t)},
		mouse = ie.mouse_modes(p),
		bracketed_paste = p.bracketed_paste,
		report_focus = p.report_focus,
	}
	return {mouse_captured = p.mouse_mode != .None, alt_screen = p.in_alt_screen, sync_output = p.sync_output, input_modes = modes}
}

// history_rows answers HISTORY_REQ: lines [from, to) of a grid, oldest first.
// truncated = some of them already left the core's history ring.
history_rows :: proc(
	t: ^terminal.Terminal,
	s: ^ss.Attach_Sync,
	grid: ss.Grid_Id,
	from, to: ss.Line,
	allocator: mem.Allocator,
) -> (rows: []ss.Row, styles: []ss.Style_Define, truncated: bool, err: ss.Error) {
	err = .Not_Implemented
	return
}
