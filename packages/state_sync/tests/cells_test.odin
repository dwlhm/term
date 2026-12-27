package state_sync_tests

// S4b: the viewer's grid storage (state_sync/cells) holds, cell by cell, what
// the core's grid holds: text (grapheme clusters, wide characters), colours,
// attributes, underline decoration, hyperlinks, wrap flags and the cursor.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import ss ".."
import cells "../cells"
import terminal "../../vt"
import extension "../../vt/extension"
import grid "../../vt/grid"

@(private = "file")
_Viewer :: struct {
	term: terminal.Terminal,
	cm:   cells.Cell_Mirror,
}

@(private = "file")
_viewer_open :: proc(rows, cols: int) -> ^_Viewer {
	v := new(_Viewer)
	terminal.terminal_init(&v.term, rows, cols)
	cells.cells_init(&v.cm, &v.term)
	return v
}

@(private = "file")
_viewer_close :: proc(v: ^_Viewer) {
	cells.cells_destroy(&v.cm)
	terminal.terminal_destroy(&v.term)
	free(v)
}

// _sync builds the core's next frame, applies it to the viewer and acks it.
@(private = "file")
_sync :: proc(t: ^testing.T, r: ^Rig, v: ^_Viewer) -> bool {
	f, ok := rig_frame(t, r)
	if !ok do return false
	if !testing.expect_value(t, cells.cells_apply(&v.cm, &f), ss.Error.None) do return false
	return testing.expect_value(t, ss.sync_ack(&r.sync, f.seq), ss.Error.None)
}

@(private = "file")
_cell_text :: proc(t: ^terminal.Terminal, row, col: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	terminal.terminal_cell_append_utf8(&b, &t.egc_pool, terminal.terminal_get_cell(t, row, col))
	return strings.to_string(b)
}

// _same_cells: every visible cell of the viewer equals the core's.
@(private = "file")
_same_cells :: proc(t: ^testing.T, r: ^Rig, v: ^_Viewer, loc := #caller_location) -> bool {
	core, view := &r.term, &v.term
	if !testing.expectf(t, core.rows == view.rows && core.cols == view.cols, "size %dx%d vs %dx%d", core.rows, core.cols, view.rows, view.cols, loc = loc) do return false
	for row in 0 ..< core.rows {
		cr, vr := grid.grid_get_row(&core.grid, row), grid.grid_get_row(&view.grid, row)
		if !testing.expectf(t, cr.wrap == vr.wrap, "row %d wrap", row, loc = loc) do return false
		for col in 0 ..< core.cols {
			if !_same_cell(t, core, view, row, col, loc) do return false
		}
	}
	cc, vc := core.parser.cursor, view.parser.cursor
	return testing.expectf(t, cc.row == vc.row && cc.col == vc.col, "cursor %d,%d vs %d,%d", cc.row, cc.col, vc.row, vc.col, loc = loc)
}

@(private = "file")
_same_cell :: proc(t: ^testing.T, core, view: ^terminal.Terminal, row, col: int, loc: runtime.Source_Code_Location) -> bool {
	a, b := terminal.terminal_get_cell(core, row, col), terminal.terminal_get_cell(view, row, col)
	da, db := terminal.terminal_get_direct_color(core, row, col), terminal.terminal_get_direct_color(view, row, col)
	ta, tb := _cell_text(core, row, col), _cell_text(view, row, col)
	// A direct colour hides the cell's palette index (it may be a stale one), so
	// colours compare as the renderer shows them.
	ok := ta == tb && a.style == b.style && a.flags == b.flags
	ok &&= (da.has_fg || a.fg == b.fg) && (da.has_bg || a.bg == b.bg)
	ok &&= da.has_fg == db.has_fg && da.has_bg == db.has_bg && (!da.has_fg || da.fg == db.fg) && (!da.has_bg || da.bg == db.bg)
	ok &&= da.underline_style == db.underline_style && da.underline == db.underline
	ok &&= extension.hyperlinks_uri(&core.hyperlinks, da.link_id) == extension.hyperlinks_uri(&view.hyperlinks, db.link_id)
	return testing.expectf(t, ok, "cell %d,%d: core %q %v %v, viewer %q %v %v", row, col, ta, a, da, tb, b, db, loc = loc)
}

@(test)
test_cells_match_core_on_a_rich_screen :: proc(t: ^testing.T) {
	r := rig_open(t, 12, 40)
	defer rig_close(r)
	v := _viewer_open(12, 40)
	defer _viewer_close(v)
	feed_random_mix(r)
	rig_feed(r, "\x1b[1;1He\xcc\x81 \xf0\x9f\x91\x8d\xf0\x9f\x8f\xbd \xe6\xbc\xa2\xe5\xad\x97 \x1b[38;2;10;20;30m\x1b[48;5;17mTC\x1b[0m")
	rig_feed(r, "\x1b[2;1H\x1b[4:3m\x1b[58;2;1;2;3mCUR\x1b[0m \x1b]8;;https://example.com\x07LINK\x1b]8;;\x07 \x1b[7;9mINV\x1b[0m")
	// Palette 7 / 0 (SGR 37, 40, 38;5;7) apart from the defaults (SGR 39, 49), erases included.
	rig_feed(r, "\x1b[3;1H\x1b[37mW\x1b[39mD\x1b[40mK\x1b[49mN\x1b[38;5;7;48;5;0m\xe6\xbc\xa2\x1b[K\x1b[0m")
	if !_sync(t, r, v) do return
	_same_cells(t, r, v)
}

@(test)
test_cells_follow_scrolling_and_resizes :: proc(t: ^testing.T) {
	r := rig_open(t, 8, 30)
	defer rig_close(r)
	v := _viewer_open(8, 30)
	defer _viewer_close(v)
	for i in 0 ..< 40 {
		rig_feed(r, fmt.tprintf("\x1b[3%dmline %d\x1b[0m with a tail long enough to wrap the row\r\n", i % 8, i))
		if !_sync(t, r, v) || !_same_cells(t, r, v) do return
	}
	// Before any resize: rows that scrolled off are the viewer's history (a
	// resize starts a new epoch, which drops it until the core backfills, S5).
	if !testing.expectf(t, v.term.grid.history_count > 0, "rows that scrolled off are the viewer's history") do return
	for cols in ([]int{25, 20, 15, 20, 25, 30}) {
		terminal.terminal_resize(&r.term, 8, cols)
		if !_sync(t, r, v) || !_same_cells(t, r, v) do return
	}
}

// The manual check's case: scroll, then a resize (split) starts a new epoch;
// the viewer's history comes back by backfill and reads like the core's.
@(test)
test_cells_history_returns_after_a_resize :: proc(t: ^testing.T) {
	r := rig_open(t, 8, 30, ss.History_Budget{256 << 10, ss.DEFAULT_HISTORY_MAX})
	defer rig_close(r)
	v := _viewer_open(8, 30)
	defer _viewer_close(v)
	for i in 0 ..< 60 do rig_feed(r, fmt.tprintf("history line %d\r\n", i))
	if !_sync(t, r, v) do return
	terminal.terminal_resize(&r.term, 8, 20)
	for _ in 0 ..< 20 {
		if !_sync(t, r, v) do return
		if !ss.sync_history_due(&r.sync) do break
	}
	core, view := &r.term.grid, &v.term.grid
	if !testing.expect_value(t, view.history_count, core.history_count) do return
	for i in 1 ..= core.history_count {
		want, got := _grid_row_text(&r.term, -i), _grid_row_text(&v.term, -i)
		if !testing.expectf(t, want == got, "history row -%d: core %q, viewer %q", i, want, got) do return
	}
}

@(private = "file")
_grid_row_text :: proc(t: ^terminal.Terminal, row: int) -> string {
	gr := grid.grid_get_row(&t.grid, row)
	if gr == nil do return "<none>"
	b := strings.builder_make(context.temp_allocator)
	for c in gr.cells do terminal.terminal_cell_append_utf8(&b, &t.egc_pool, c)
	return strings.trim_right(strings.to_string(b), " ")
}

// OSC 8400 surfaces: the viewer mirrors each one the core has, with the same
// rows, and drops it when the core closes it.
@(test)
test_cells_mirror_surfaces :: proc(t: ^testing.T) {
	r := rig_open(t, 12, 40)
	defer rig_close(r)
	v := _viewer_open(12, 40)
	defer _viewer_close(v)
	rig_feed(r, "root\x1b]8400;3;7;12;3;0;0;0;5;2;1;VGl0bGU=\x07in popup\r\nline 2")
	if !_sync(t, r, v) do return
	cs, vs := terminal.terminal_surface_find(&r.term, 7), terminal.terminal_surface_find(&v.term, 7)
	if !testing.expect(t, cs != nil && vs != nil, "popup 7 on both sides") do return
	testing.expect_value(t, terminal.terminal_surface_title(vs), "Title")
	testing.expect_value(t, vs.grid.col_count, cs.grid.col_count)
	testing.expect_value(t, vs.grid.row_count, cs.grid.row_count)
	for row in 0 ..< cs.grid.row_count {
		want, got := _surface_text(&r.term, cs, row), _surface_text(&v.term, vs, row)
		testing.expectf(t, want == got, "popup row %d: core %q, viewer %q", row, want, got)
	}
	rig_feed(r, "\x1b]8400;6;7\x07")
	if !_sync(t, r, v) do return
	testing.expect(t, terminal.terminal_surface_find(&v.term, 7) == nil, "the closed popup is gone from the viewer")
}

// The viewer follows a popup's resizable and accept_input, also when nothing else changes.
@(test)
test_cells_mirror_popup_toggles :: proc(t: ^testing.T) {
	r := rig_open(t, 12, 40)
	defer rig_close(r)
	v := _viewer_open(12, 40)
	defer _viewer_close(v)
	Case :: struct { fields: string, resizable, accept_input: bool }
	for c in ([?]Case{{"", true, true}, {";0", false, true}, {";1;0", true, false}, {";0;0", false, false}, {";1;1", true, true}}) {
		rig_feed(r, fmt.tprintf("\x1b]8400;3;7;12;3;0;0;0;5;1;1;VGl0bGU=%s\x07", c.fields))
		if !_sync(t, r, v) do return
		s := terminal.terminal_surface_find(&v.term, 7)
		if !testing.expect(t, s != nil, "popup 7 is mirrored") do return
		testing.expectf(t, s.resizable == c.resizable && s.accept_input == c.accept_input, "%q: resizable %v, accept_input %v", c.fields, s.resizable, s.accept_input)
		testing.expect_value(t, v.term.focused_surface_id, u16(7) if c.accept_input else 0)
	}
}

@(private = "file")
_surface_text :: proc(t: ^terminal.Terminal, s: ^terminal.Terminal_Surface, row: int) -> string {
	gr := grid.grid_get_row(&s.grid, row)
	b := strings.builder_make(context.temp_allocator)
	for c in gr.cells do terminal.terminal_cell_append_utf8(&b, &t.egc_pool, c)
	return strings.trim_right(strings.to_string(b), " ")
}
