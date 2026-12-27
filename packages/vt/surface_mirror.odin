package vt

// A surface as a viewer mirrors it from the core (state sync, D9): the core
// keeps the program's surfaces and their layout; a viewer creates, updates and
// sizes its copies from what the core reports, never from layout of its own.

import damage "damage"
import extension "extension"
import grid "grid"
import parser "parser"

Surface_State :: struct {
	id, parent_id: u16,
	kind:          Surface_Kind,
	visible:       bool,
	split_dir:     extension.Surface_Split_Dir,
	split_ratio:   int,
	anchor:        extension.Surface_Anchor,
	req_x, req_y:  int,
	z:             int,
	chrome:        extension.Surface_Chrome,
	title:         string,
	resizable:     bool,
	accept_input:  bool,
	image_id:     u32,
	fit:           extension.Surface_Fit,
	cols, rows:    int, // the surface grid's size
}

terminal_surface_state :: proc(s: ^Terminal_Surface) -> Surface_State {
	return {
		id = s.id, parent_id = s.parent_id, kind = s.kind, visible = s.visible,
		split_dir = s.split_dir, split_ratio = s.split_ratio, anchor = s.anchor,
		req_x = s.req_x, req_y = s.req_y, z = s.z, chrome = s.chrome,
		title = terminal_surface_title(s),
		resizable = s.resizable, accept_input = s.accept_input,
		image_id = s.image_id, fit = s.fit,
		cols = s.grid.col_count, rows = s.grid.row_count,
	}
}

// terminal_surface_mirror creates or updates surface st.id as the core
// reports it. A grid whose size changed starts empty: the core sends all of
// its rows again.
terminal_surface_mirror :: proc(t: ^Terminal, st: Surface_State) -> ^Terminal_Surface {
	if t == nil || st.id == 0 do return nil
	s := terminal_surface_find(t, st.id)
	if s == nil {
		if len(t.surfaces) >= MAX_SURFACES do return nil
		if t.surfaces == nil do t.surfaces = make([dynamic]Terminal_Surface, 0, 8, t.allocator)
		t.retarget = true // append may move every surface
		append(&t.surfaces, Terminal_Surface{id = st.id})
		s = &t.surfaces[len(t.surfaces) - 1]
		grid.grid_init(&s.grid, max(1, st.rows), max(1, st.cols), t.allocator)
		damage.damage_init(&s.damage, max(1, st.rows), max(1, st.cols), t.allocator)
		_surface_init_parser(t, s, max(1, st.rows), max(1, st.cols))
	} else if s.grid.row_count != st.rows || s.grid.col_count != st.cols {
		_ = terminal_surface_resize_grid(&s.grid, &s.damage, &s.parser, max(1, st.rows), max(1, st.cols))
		grid.grid_clear_all(&s.grid, &s.damage)
		grid.grid_clear_history(&s.grid)
	}
	s.parent_id, s.kind, s.visible = st.parent_id, st.kind, st.visible
	s.split_dir, s.split_ratio, s.anchor = st.split_dir, st.split_ratio, st.anchor
	s.req_x, s.req_y, s.req_w, s.req_h = st.req_x, st.req_y, st.cols, st.rows
	s.z, s.chrome = st.z, st.chrome
	s.resizable, s.accept_input = st.resizable, st.accept_input
	s.image_id, s.fit = st.image_id, st.fit
	s.title_len = copy(s.title_buf[:], st.title)
	s.cell_rect[2], s.cell_rect[3] = st.cols, st.rows
	t.surfaces_dirty = true
	return s
}

// terminal_surface_unmirror drops surface id the core no longer has. Unlike
// terminal_surface_close it lays nothing out again: sizes come from the core.
terminal_surface_unmirror :: proc(t: ^Terminal, id: u16) {
	if t == nil do return
	for i in 0 ..< len(t.surfaces) {
		if t.surfaces[i].id != id do continue
		if t.active_surface_id == id do _ = terminal_surface_target(t, 0)
		if t.focused_surface_id == id do t.focused_surface_id = 0
		grid.grid_destroy(&t.surfaces[i].grid)
		damage.damage_destroy(&t.surfaces[i].damage)
		parser.parser_destroy(&t.surfaces[i].parser)
		ordered_remove(&t.surfaces, i)
		t.retarget = true
		t.surfaces_dirty = true
		return
	}
}
