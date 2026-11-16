package state_sync_cells

// A viewer's storage for frames: the cells, cursor and modes of a
// terminal.Terminal that is never fed PTY bytes. The GUI keeps reading the
// grid, damage and parser fields it always read; only how they are filled
// changes (no parsing, no reflow: D1). Cells are written exactly as the
// core's parser writes them (wide characters, grapheme clusters, direct
// colours, hyperlinks), so a row reads back the same as on the core.

import ss ".."
import terminal "../../../src/core/terminal"
import cell "../../../src/core/terminal/cell"
import egc "../../../src/core/terminal/egc"
import extension "../../../src/core/terminal/extension"
import grid "../../../src/core/terminal/grid"
import uw "../../../src/core/unicode_width"

Cell_Mirror :: struct {
	using client: ss.Client_Seq,
	term:         ^terminal.Terminal,
	top_line:     ss.Line,
	styles:       map[u16]ss.Style,
	links:        map[u16]u16, // frame link id → term.hyperlinks id
	cluster:      [dynamic]rune,
}

cells_init :: proc(cm: ^Cell_Mirror, t: ^terminal.Terminal, allocator := context.allocator) {
	cm^ = {term = t}
	cm.styles = make(map[u16]ss.Style, allocator)
	cm.links = make(map[u16]u16, allocator)
	cm.cluster = make([dynamic]rune, 0, 8, allocator)
}

cells_destroy :: proc(cm: ^Cell_Mirror) {
	delete(cm.styles)
	delete(cm.links)
	delete(cm.cluster)
	cm^ = {}
}

// cells_apply takes cm.term to f's state. Events other than the title go to
// out_events, still pointing into f.
cells_apply :: proc(cm: ^Cell_Mirror, f: ^ss.Frame, out_events: ^[dynamic]ss.Event = nil) -> ss.Error {
	new_epoch := ss.client_accept(&cm.client, f) or_return
	if new_epoch {
		clear(&cm.styles)
		clear(&cm.links)
	}
	for d in f.styles do cm.styles[d.id] = d.style
	for d in f.links do cm.links[d.id] = _local_link(cm.term, d.uri)
	for &v in f.views do if v.grid == 0 do _apply_view(cm, &v, new_epoch)
	_apply_cursor(cm.term, f.cursor)
	if h, changed := f.hints.?; changed do _apply_hints(cm.term, h)
	for ev in f.events {
		if title, is_title := ev.(ss.Title_Event); is_title {
			cm.term.title_len = copy(cm.term.title_buf[:], title.text)
		} else if out_events != nil {
			if _, unknown := ev.(ss.Unknown_Event); !unknown do append(out_events, ev)
		}
	}
	return .None
}

// _local_link registers a URI in the viewer's table without making it the
// active link (nothing is being printed here).
@(private = "file")
_local_link :: proc(t: ^terminal.Terminal, uri: string) -> u16 {
	active := t.hyperlinks.active
	id := extension.hyperlinks_set(&t.hyperlinks, uri)
	t.hyperlinks.active = active
	return id
}

// _apply_view: a new epoch replaces the whole screen at the core's size;
// otherwise the screen scrolls by how far top_line moved (rows leaving the top
// become the grid's history), then the changed rows are written.
@(private = "file")
_apply_view :: proc(cm: ^Cell_Mirror, v: ^ss.Grid_View, new_epoch: bool) {
	t := cm.term
	g := &t.grid
	if new_epoch {
		if int(v.rows) != t.rows || int(v.cols) != t.cols do terminal.terminal_resize(t, int(v.rows), int(v.cols))
		grid.grid_clear_all(g, &t.damage)
		grid.grid_clear_history(g)
	} else if delta := v.top_line - cm.top_line; delta > 0 {
		_ = grid.grid_scroll_up(g, &t.damage, 0, g.row_count - 1, int(min(delta, i64(g.row_count))))
	}
	g.scrolled = v.top_line
	cm.top_line = v.top_line
	for row in v.changed {
		i := int(row.line - v.top_line)
		if i >= 0 && i < g.row_count do _write_row(cm, i, row)
	}
}

@(private = "file")
_write_row :: proc(cm: ^Cell_Mirror, i: int, row: ss.Row) {
	t := cm.term
	g := &t.grid
	grid.grid_clear_line(g, &t.damage, i)
	col := 0
	for run in row.runs {
		c, dc := _cell_style(cm, run)
		col = _write_run(cm, i, col, run.text, c, dc)
	}
	if r := grid.grid_get_row(g, i); r != nil {
		r.wrap = .Wrap in row.flags
		r.is_prompt = .Prompt in row.flags
	}
}

// _write_run writes text's grapheme clusters from col on; a cluster two
// cells wide takes a lead cell and a continuation cell, as the parser writes.
@(private = "file")
_write_run :: proc(cm: ^Cell_Mirror, row, start: int, text: string, base: cell.Semantic_Cell, dc: cell.Direct_Color) -> int {
	col := start
	clear(&cm.cluster)
	for r in text {
		if len(cm.cluster) > 0 && !uw.should_extend(cm.cluster[:], r) {
			col = _write_cluster(cm, row, col, base, dc)
			clear(&cm.cluster)
		}
		append(&cm.cluster, r)
	}
	if len(cm.cluster) > 0 do col = _write_cluster(cm, row, col, base, dc)
	return col
}

@(private = "file")
_write_cluster :: proc(cm: ^Cell_Mirror, row, col: int, base: cell.Semantic_Cell, dc: cell.Direct_Color) -> int {
	t := cm.term
	c := base
	c.char = cm.cluster[0]
	if len(cm.cluster) > 1 {
		if idx, ok := egc.egc_pool_alloc(&t.egc_pool, cm.cluster[:]); ok {
			c.char = egc.EGC_INDEX_BASE + rune(idx)
			c.flags += {.Has_Egc}
		}
	}
	if uw.cluster_width(cm.cluster[:]) < 2 {
		_ = grid.grid_set_cell(&t.grid, &t.damage, row, col, c, dc)
		return col + 1
	}
	c.flags += {.Wide_Lead}
	_ = grid.grid_set_cell(&t.grid, &t.damage, row, col, c, dc)
	cont := cell.cell_make(' ', base.fg, base.bg, base.style, base.flags + {.Wide_Continuation})
	_ = grid.grid_set_cell(&t.grid, &t.damage, row, col + 1, cont, dc)
	return col + 2
}

// _cell_style: a run's style as the cell and side storage the parser fills.
@(private = "file")
_cell_style :: proc(cm: ^Cell_Mirror, run: ss.Run) -> (c: cell.Semantic_Cell, dc: cell.Direct_Color) {
	st := cm.styles[run.style]
	c = cell.CELL_DEFAULT
	c.style = st.flags
	c.fg = st.fg.index if st.fg.kind == .Palette else 7
	c.bg = st.bg.index if st.bg.kind == .Palette else 0
	if st.fg.kind == .Rgb do dc.fg, dc.has_fg = st.fg.rgb, true
	if st.bg.kind == .Rgb do dc.bg, dc.has_bg = st.bg.rgb, true
	if dc.has_fg || dc.has_bg do c.flags += {.Has_Direct_Color}
	ul := cell.Underline_Color{mode = .Default}
	switch st.underline_color.kind {
	case .Default:
	case .Palette: ul = {mode = .Palette, index = st.underline_color.index}
	case .Rgb:     ul = {mode = .Rgb, rgb = st.underline_color.rgb}
	}
	if cell.underline_decor_needed(st.underline, ul) {
		dc.underline_style, dc.underline = st.underline, ul
		c.flags += {.Has_Underline_Decor}
	}
	if run.link != 0 {
		if id, held := cm.links[run.link]; held && id != 0 {
			dc.link_id = id
			c.flags += {.Has_Hyperlink}
		}
	}
	return
}

@(private = "file")
_apply_cursor :: proc(t: ^terminal.Terminal, c: ss.Cursor) {
	cur := &t.parser.cursor
	cur.row = clamp(int(c.row), 0, max(t.rows - 1, 0))
	cur.col = clamp(int(c.col), 0, max(t.cols - 1, 0))
	cur.shape, cur.blinking, cur.visible = c.shape, c.blink, c.visible
}

// _apply_hints sets the parser fields the viewer reads its modes from.
@(private = "file")
_apply_hints :: proc(t: ^terminal.Terminal, h: ss.Ui_Hints) {
	p := &t.parser
	m := h.input_modes
	p.cursor_key_mode = m.key.app_cursor
	p.kbd_flags[0] = m.key.kitty_flags
	p.kbd_depth = 1 if m.key.kitty_flags != 0 else 0
	p.mouse_mode, p.mouse_format = m.mouse.mode, m.mouse.format
	p.bracketed_paste, p.report_focus = m.bracketed_paste, m.report_focus
	p.in_alt_screen, p.sync_output = h.alt_screen, h.sync_output
}
