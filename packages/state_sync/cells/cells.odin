package state_sync_cells

// A viewer's storage for frames: the cells, cursor and modes of a
// terminal.Terminal that is never fed PTY bytes. The GUI keeps reading the
// grid, damage and parser fields it always read; only how they are filled
// changes (no parsing, no reflow: D1). Cells are written exactly as the
// core's parser writes them (wide characters, grapheme clusters, direct
// colours, hyperlinks), so a row reads back the same as on the core.

import ss ".."
import terminal "../../vt"
import cell "../../vt/cell"
import damage "../../vt/damage"
import egc "../../vt/egc"
import extension "../../vt/extension"
import grid "../../vt/grid"
import uw "../../vt/unicode_width"

Cell_Mirror :: struct {
	using client: ss.Client_Seq,
	term:         ^terminal.Terminal,
	styles:       map[u16]ss.Style,
	links:        map[u16]u16, // frame link id → term.hyperlinks id
	cluster:      [dynamic]rune,
	images:       Image_Store,
	history:      History_Store, // grid 0's lines; its history is made from here (history.odin)
}

cells_init :: proc(cm: ^Cell_Mirror, t: ^terminal.Terminal, allocator := context.allocator) {
	cm^ = {term = t}
	cm.styles = make(map[u16]ss.Style, allocator)
	cm.links = make(map[u16]u16, allocator)
	cm.cluster = make([dynamic]rune, 0, 8, allocator)
	_images_init(&cm.images, allocator)
	_history_init(cm, allocator)
}

cells_destroy :: proc(cm: ^Cell_Mirror) {
	_images_destroy(cm)
	_history_destroy(cm)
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
		terminal.terminal_surfaces_destroy(cm.term) // the core describes every surface again
		cm.term.title_len = 0 // the core sends the title again when one is set
	}
	for d in f.styles do cm.styles[d.id] = d.style
	for d in f.links do cm.links[d.id] = _local_link(cm.term, d.uri)
	for gc in f.grids do _apply_grid_change(cm.term, gc)
	for &v in f.views do _apply_view(cm, &v, new_epoch)
	_apply_cursor(cm.term, f.cursor)
	if h, changed := f.hints.?; changed do _apply_hints(cm.term, h)
	_images_apply(cm, f, new_epoch) // after the view and hints: placements seat on the screen now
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
// otherwise the screen scrolls as far as top_line moved. Grid 0 keeps every
// line in its store (rows leaving the top are history there already; lines
// below top_line fill it in); a surface keeps its history in its grid,
// rows below top_line filling it in place or extending it upward (they come
// newest first).
@(private = "file")
_apply_view :: proc(cm: ^Cell_Mirror, v: ^ss.Grid_View, new_epoch: bool) {
	t := cm.term
	g, d, _ := terminal.terminal_surface_parts(t, u16(v.grid))
	if v.grid != 0 && terminal.terminal_surface_find(t, u16(v.grid)) == nil do return
	if new_epoch && v.grid == 0 {
		_history_clear(cm)
		grid.grid_clear_history(g)
		if int(v.rows) != t.rows || int(v.cols) != t.cols {
			terminal.terminal_resize(t, int(v.rows), int(v.cols))
			_history_fit(cm)
		}
		grid.grid_clear_all(g, d)
	} else if !new_epoch {
		for left := v.top_line - g.scrolled; left > 0; {
			n := int(min(left, i64(g.row_count)))
			_ = grid.grid_scroll_up(g, d, 0, g.row_count - 1, n)
			left -= i64(n)
		}
	}
	g.scrolled = v.top_line
	if v.grid != 0 {
		if v.history_count == 0 && g.history_count > 0 {
			grid.grid_clear_history(g)
		}
		for row in v.changed do _apply_row(cm, g, d, v.top_line, row)
		return
	}
	history_changed := false
	for row in v.changed {
		_history_put(cm, row)
		i := int(row.line - v.top_line)
		if i >= 0 && i < g.row_count {
			_write_row(cm, grid.grid_get_row(g, i), row)
			damage.damage_mark_row(d, i)
		} else if i < 0 {
			history_changed = true
		}
	}
	// Made history rows are keyed by line: only a history line that changed
	// or went makes them stale, not scrolling.
	if _history_trim(cm, v.top_line, v.history_count) || history_changed do grid.grid_history_invalidate(g)
}

// _apply_row writes a visible row, fills history in place, or extends it
// upward (history arrives newest first).
@(private = "file")
_apply_row :: proc(cm: ^Cell_Mirror, g: ^grid.Grid, d: ^damage.Damage_Tracker, top: ss.Line, row: ss.Row) {
	i := int(row.line - top)
	switch {
	case i >= g.row_count:
	case i >= 0:
		_write_row(cm, grid.grid_get_row(g, i), row)
		damage.damage_mark_row(d, i)
	case i >= -g.history_count:
		_write_row(cm, grid.grid_get_row(g, i), row)
	case i == -g.history_count - 1:
		_write_row(cm, grid.grid_history_prepend(g), row)
	}
}

// _apply_grid_change mirrors a surface the core created, changed or closed.
@(private = "file")
_apply_grid_change :: proc(t: ^terminal.Terminal, gc: ss.Grid_Change) {
	d := gc.desc
	if gc.op == .Destroy {
		terminal.terminal_surface_unmirror(t, u16(d.id))
		return
	}
	_ = terminal.terminal_surface_mirror(t, {
		id = u16(d.id), parent_id = u16(d.parent), kind = .Popup if d.kind == .Popup else .Split,
		visible = d.visible, split_dir = extension.Surface_Split_Dir(d.dir & 3), split_ratio = int(d.ratio),
		anchor = extension.Surface_Anchor(min(d.anchor, 2)), req_x = int(d.rect[0]), req_y = int(d.rect[1]),
		z = int(d.z), chrome = extension.Surface_Chrome(min(d.chrome, 2)), title = d.title,
		image_id = d.image, fit = extension.Surface_Fit(min(d.fit, u8(max(extension.Surface_Fit)))),
		cols = int(max(d.rect[2], 1)), rows = int(max(d.rect[3], 1)),
		resizable = .Resizable in d.flags, accept_input = .Accept_Input in d.flags,
	})
}

@(private)
_write_row :: proc(cm: ^Cell_Mirror, r: ^grid.Row, row: ss.Row) {
	if r == nil do return
	grid.grid_row_reset(r)
	col := 0
	for run in row.runs {
		c, dc := _cell_style(cm, run)
		col = _write_run(cm, r, col, run.text, c, dc)
	}
	r.wrap = .Wrap in row.flags
	r.is_prompt = .Prompt in row.flags
}

// _write_run writes text's grapheme clusters from col on; a cluster two
// cells wide takes a lead cell and a continuation cell, as the parser writes.
@(private = "file")
_write_run :: proc(cm: ^Cell_Mirror, r: ^grid.Row, start: int, text: string, base: cell.Semantic_Cell, dc: cell.Direct_Color) -> int {
	col := start
	clear(&cm.cluster)
	for ch in text {
		if len(cm.cluster) > 0 && !uw.should_extend(cm.cluster[:], ch) {
			col = _write_cluster(cm, r, col, base, dc)
			clear(&cm.cluster)
		}
		append(&cm.cluster, ch)
	}
	if len(cm.cluster) > 0 do col = _write_cluster(cm, r, col, base, dc)
	return col
}

@(private = "file")
_write_cluster :: proc(cm: ^Cell_Mirror, r: ^grid.Row, col: int, base: cell.Semantic_Cell, dc: cell.Direct_Color) -> int {
	c := base
	c.char = cm.cluster[0]
	if len(cm.cluster) > 1 {
		if idx, ok := egc.egc_pool_alloc(&cm.term.egc_pool, cm.cluster[:]); ok {
			c.char = egc.EGC_INDEX_BASE + rune(idx)
			c.flags += {.Has_Egc}
		}
	}
	if uw.cluster_width(cm.cluster[:]) < 2 {
		_put(r, col, c, dc)
		return col + 1
	}
	c.flags += {.Wide_Lead}
	_put(r, col, c, dc)
	_put(r, col + 1, cell.cell_make(' ', base.fg, base.bg, base.style, base.flags + {.Wide_Continuation}), dc)
	return col + 2
}

// _put stores one cell as grid_set_cell does, side storage included.
@(private = "file")
_put :: proc(r: ^grid.Row, col: int, c: cell.Semantic_Cell, dc: cell.Direct_Color) {
	if col < 0 || col >= len(r.cells) do return
	r.cells[col] = c
	decorated := .Has_Direct_Color in c.flags || .Has_Hyperlink in c.flags || .Has_Underline_Decor in c.flags
	r.direct_colors[col] = dc if decorated else {}
	r.occ = max(r.occ, u16(col + 1))
}

// _cell_style: a run's style as the cell and side storage the parser fills.
@(private = "file")
_cell_style :: proc(cm: ^Cell_Mirror, run: ss.Run) -> (c: cell.Semantic_Cell, dc: cell.Direct_Color) {
	st := cm.styles[run.style]
	c = cell.CELL_DEFAULT
	c.style = st.flags
	c.fg = st.fg.index if st.fg.kind == .Palette else 7
	c.bg = st.bg.index if st.bg.kind == .Palette else 0
	if st.fg.kind == .Palette do c.flags += cell.cell_palette_flag(c.fg, .Fg_Explicit)
	if st.bg.kind == .Palette do c.flags += cell.cell_palette_flag(c.bg, .Bg_Explicit)
	if st.fg.kind == .Rgb do dc.fg, dc.has_fg = st.fg.rgb, true
	if st.bg.kind == .Rgb do dc.bg, dc.has_bg = st.bg.rgb, true
	if dc.has_fg || dc.has_bg do c.flags += {.Has_Direct_Color}
	ul := cell.Underline_Color{mode = .Default}
	switch st.underline_color.kind {
	case .Default:
	case .Palette: ul = {mode = .Palette, index = st.underline_color.index}
	case .Rgb:     ul = {mode = .Rgb, rgb = st.underline_color.rgb}
	}
	if cell.underline_decor_needed(st.underline, ul, st.overline) {
		dc.underline_style, dc.underline, dc.overline = st.underline, ul, st.overline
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
	p.modify_other_keys = m.key.modify_other_keys
	p.keypad_app = m.key.keypad_app
	p.mouse_mode, p.mouse_format = m.mouse.mode, m.mouse.format
	p.bracketed_paste, p.report_focus = m.bracketed_paste, m.report_focus
	p.in_alt_screen, p.sync_output = h.alt_screen, h.sync_output
	if p.reverse_video != h.reverse_video do damage.damage_mark_all(&t.damage) // every cell changes look
	p.reverse_video = h.reverse_video
	t.progress = {state = extension.Progress_State(min(h.progress.state, 4)), value = min(h.progress.value, 100)}
	t.icon_image_id = h.icon_image
	t.colors.colors = {
		rgb = {.Foreground = h.default_fg, .Background = h.default_bg, .Cursor = h.cursor_color},
		set = transmute(extension.Dynamic_Color_Set)h.colors_set,
	}
	palette := extension.Palette_Colors{rgb = h.palette.rgb, set = h.palette.set}
	if palette != t.colors.palette do damage.damage_mark_all(&t.damage) // cells of a changed entry change look
	t.colors.palette = palette
	if t.focused_surface_id != u16(h.focused_grid) {
		t.focused_surface_id = u16(h.focused_grid)
		t.focus_requested = true // the GUI moves its pane focus
	}
}
