package state_sync_build

// The core side of the model: the only code that reads a session's grids to
// make frames and history rows. MSG_SNAPSHOT (term session read) uses the same
// row extraction (rows.odin), so both always describe a row identically (SS39).

import "core:mem"
import ss ".."
import terminal "../../vt"
import extension "../../vt/extension"
import grid "../../vt/grid"
import ie "../../vt/input_encode"

// frame_build fills out with what the client of s lacks, from the frame sent
// before to t's state now, and records it as sent. Frame memory comes from
// allocator (an arena the caller frees once the frame is encoded).
// events: what the program sent besides screen state since the last frame
// (the caller drained them from the Terminal's outbox); a title change is
// added here.
frame_build :: proc(t: ^terminal.Terminal, s: ^ss.Attach_Sync, out: ^ss.Frame, allocator: mem.Allocator, events: []ss.Event = nil) -> ss.Error {
	b := _Builder{t = t, s = s, allocator = allocator}
	_begin(&b)
	if !_rows(&b) {
		// The style table is full: start over in a new epoch with empty tables.
		s.full = true
		b = _Builder{t = t, s = s, allocator = allocator}
		_begin(&b)
		_ = _rows(&b)
	}
	_images(&b)
	s.last_seq += 1
	out^ = {
		seq = s.last_seq, base_seq = s.last_seq - 1, epoch = s.epoch,
		views = b.views[:], styles = b.styles[:], links = b.links[:], grids = b.grids[:],
		images = b.images[:], places = b.places[:], unplaces = b.unplaces[:], undefines = b.undefines[:],
		cursor = _cursor(t),
	}
	hints := _hints(t)
	if b.epoch_started || hints != s.hints do out.hints = hints
	s.hints, s.cursor = hints, out.cursor
	out.events = _events(&b, events)
	return .None
}

@(private)
_Builder :: struct {
	t:             ^terminal.Terminal,
	s:             ^ss.Attach_Sync,
	allocator:     mem.Allocator,
	epoch_started: bool,
	views:         [dynamic]ss.Grid_View,
	styles:        [dynamic]ss.Style_Define,
	links:         [dynamic]ss.Link_Define,
	grids:         [dynamic]ss.Grid_Change,
	images:        [dynamic]ss.Image_Define,
	places:        [dynamic]ss.Placement,
	unplaces:      [dynamic]u32,
	undefines:     [dynamic]u32,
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
		// The client dropped its history with the old epoch: backfill it.
		s.backfill_next, s.backfill_bytes = g.scrolled, 0
		s.backfill_done = s.budget.min == 0
	}
	s.layout_gen, s.alt_screen = g.layout_gen, alt
	s.rows, s.cols = u16(g.row_count), u16(g.col_count)
	_alloc(b)
}

@(private)
_alloc :: proc(b: ^_Builder) {
	b.views = make([dynamic]ss.Grid_View, 0, 1, b.allocator)
	b.styles = make([dynamic]ss.Style_Define, 0, 8, b.allocator)
	b.links = make([dynamic]ss.Link_Define, 0, 0, b.allocator)
	b.grids = make([dynamic]ss.Grid_Change, 0, 0, b.allocator)
	b.cells = make([dynamic]Cell_Run, 0, 16, b.allocator)
	b.text = make([dynamic]u8, 0, 256, b.allocator)
}

// _rows adds grid 0's view with every visible row the client does not hold;
// false = the style table overflowed.
@(private = "file")
_rows :: proc(b: ^_Builder) -> bool {
	g := &b.t.grid
	changed := _changed_rows(b, 0, g) or_return
	_settle_scrolled(b, g.scrolled)
	_history(b, &changed) or_return
	_add_view(b, 0, g, changed)
	return _surfaces(b)
}

// A reverse scroll can move an equally versioned row onto the same line.
// Keep the grid's scroll generation in the high half, including on retirement.
@(private)
_row_gen :: #force_inline proc(g: ^grid.Grid, gr: ^grid.Row) -> u64 {
	return (u64(g.scroll_generation) << 32) | u64(gr.generation)
}

// _changed_rows: grid id's visible rows the client does not hold, recorded
// as sent; false = the style table overflowed.
@(private)
_changed_rows :: proc(b: ^_Builder, id: ss.Grid_Id, g: ^grid.Grid) -> (changed: [dynamic]ss.Row, ok: bool) {
	changed = make([dynamic]ss.Row, 0, 4, b.allocator)
	for row in 0 ..< g.row_count {
		gr := grid.grid_get_row(g, row)
		if gr == nil do continue
		key := ss.Sent_Key{id, g.scrolled + i64(row)}
		version := _row_gen(g, gr)
		if gen, held := b.s.sent[key]; held && gen == version do continue
		r := _row(b, gr, key.line, version) or_return
		append(&changed, r)
		b.s.sent[key] = version
	}
	return changed, true
}

@(private)
_add_view :: proc(b: ^_Builder, id: ss.Grid_Id, g: ^grid.Grid, changed: [dynamic]ss.Row) {
	append(&b.views, ss.Grid_View{
		grid = id, top_line = g.scrolled, history_count = i64(g.history_count),
		rows = u16(g.row_count), cols = u16(g.col_count), changed = changed[:],
	})
}

@(private)
_row :: proc(b: ^_Builder, gr: ^grid.Row, line: ss.Line, version: u64) -> (r: ss.Row, ok: bool) {
	row_runs(b.t, gr, &b.cells, &b.text)
	runs := make([]ss.Run, len(b.cells), b.allocator)
	for c, i in b.cells {
		id := _style_id(b, c.style) or_return
		if c.link != 0 do _define_link(b, c.link)
		runs[i] = {style = id, link = c.link, cells = c.cells, text = string(b.text[c.start:c.end])}
	}
	// Run texts point into b.text: keep this row's bytes, start fresh for the next.
	b.text = make([dynamic]u8, 0, 256, b.allocator)
	r = {line = line, gen = version, runs = runs}
	if gr.wrap do r.flags += {.Wrap}
	if gr.is_prompt do r.flags += {.Prompt}
	return r, true
}

@(private)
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
@(private)
_define_link :: proc(b: ^_Builder, id: u16) {
	if b.s.links[id] do return
	b.s.links[id] = true
	append(&b.links, ss.Link_Define{id = id, uri = extension.hyperlinks_uri(&b.t.hyperlinks, id)})
}

// _events: the caller's events, after a title event when the title changed,
// or when a new epoch starts with a title set (a new epoch clears the
// client's title).
@(private = "file")
_events :: proc(b: ^_Builder, events: []ss.Event) -> []ss.Event {
	t, s := b.t, b.s
	title := string(t.title_buf[:t.title_len])
	if b.epoch_started do s.title_len = 0
	if title == string(s.title_buf[:s.title_len]) do return events
	s.title_len = copy(s.title_buf[:], title)
	all := make([]ss.Event, len(events) + 1, b.allocator)
	all[0] = ss.Title_Event{text = string(s.title_buf[:s.title_len])}
	copy(all[1:], events)
	return all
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
		key = ie.key_modes(p),
		mouse = ie.mouse_modes(p),
		bracketed_paste = p.bracketed_paste,
		report_focus = p.report_focus,
	}
	// The model's colour set has the Terminal's bits (cells.odin maps it back).
	#assert(size_of(ss.Dynamic_Color_Set) == size_of(extension.Dynamic_Color_Set))
	#assert(int(ss.Dynamic_Color.Foreground) == int(extension.Dynamic_Color.Foreground))
	#assert(int(ss.Dynamic_Color.Background) == int(extension.Dynamic_Color.Background))
	#assert(int(ss.Dynamic_Color.Cursor) == int(extension.Dynamic_Color.Cursor))
	c := t.colors.colors
	return {
		mouse_captured = p.mouse_mode != .None, alt_screen = p.in_alt_screen, sync_output = p.sync_output,
		input_modes = modes, focused_grid = ss.Grid_Id(t.focused_surface_id),
		default_fg = c.rgb[.Foreground], default_bg = c.rgb[.Background], cursor_color = c.rgb[.Cursor],
		colors_set = transmute(ss.Dynamic_Color_Set)c.set,
		reverse_video = p.reverse_video,
		palette = _palette(&t.colors.palette),
		progress = {state = u8(t.progress.state), value = t.progress.value},
		icon_image = t.icon_image_id,
	}
}

// _palette: the entries a program set; an unset entry's bytes are zero, so
// equal palettes compare equal (HINTS go out when something changed).
@(private = "file")
_palette :: proc(p: ^extension.Palette_Colors) -> (out: ss.Palette) {
	out.set = p.set
	for i in 0 ..< 256 do if extension.palette_is_set(p, u8(i)) do out.rgb[i] = p.rgb[i]
	return
}

