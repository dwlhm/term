package headless

// Surfaces of a model's terminal (OSC 8400/7502 child panes) and the root's
// size. The program hears about its surfaces through the model's write hook
// (OSC 8400;6 closed, 8 focused, 9 resized); the PTY's own size is the
// embedder's, so a root resize tells it when an in-band report is due.

import "core:fmt"
import terminal "../vt"

// model_resize sizes the terminal to cols × rows cells over xpixel × ypixel
// (0 = keep the cell size). report: the program asked for in-band resize
// reports (?2048) and the size changed; the embedder resizes the PTY first,
// then calls model_report_resize ("The terminal MUST NOT send notifications
// until the internal resize is complete").
model_resize :: proc(m: ^Terminal_Model, cols, rows, xpixel, ypixel: int) -> (report: bool) {
	p := &m.term.parser
	before := [4]int{m.term.rows, m.term.cols, p.cell_h, p.cell_w}
	terminal.terminal_resize(&m.term, rows, cols)
	if cols > 0 && xpixel > 0 && rows > 0 && ypixel > 0 {
		terminal.terminal_set_cell_size(&m.term, xpixel / cols, ypixel / rows)
	}
	after := [4]int{m.term.rows, m.term.cols, p.cell_h, p.cell_w}
	return p.in_band_resize && after != before
}

model_report_resize :: proc(m: ^Terminal_Model) {
	terminal.terminal_report_text_area(&m.term)
}

// model_root_differs: whether cols × rows over xpixel × ypixel (0 = the
// current cell) is another size than the root's.
model_root_differs :: proc(m: ^Terminal_Model, cols, rows, xpixel, ypixel: int) -> bool {
	t := &m.term
	cw := xpixel / cols if xpixel > 0 else t.parser.cell_w
	ch := ypixel / rows if ypixel > 0 else t.parser.cell_h
	return cols != t.cols || rows != t.rows || t.grid.col_count != cols || t.grid.row_count != rows ||
		cw != t.parser.cell_w || ch != t.parser.cell_h
}

// model_focus_surface focuses surface_id and, when the program has child
// surfaces, tells it (OSC 8400;8). One that accepts no input is never focused.
model_focus_surface :: proc(m: ^Terminal_Model, surface_id: u16) {
	if m.term.focused_surface_id == surface_id do return
	if s := terminal.terminal_surface_find(&m.term, surface_id); s != nil && !s.accept_input do return
	prev := m.term.focused_surface_id
	m.term.focused_surface_id = surface_id
	if len(m.term.surfaces) > 0 || prev != 0 {
		buf: [SURFACE_MSG_MAX]u8
		_write(m, fmt.bprintf(buf[:], "\x1b]8400;8;%d\x1b\\", surface_id))
	}
}

// model_close_surface closes child surface surface_id (> 0) and tells the
// program it closed and which surface has the focus (OSC 8400;6, 8).
model_close_surface :: proc(m: ^Terminal_Model, surface_id: u16) {
	if surface_id == 0 || !terminal.terminal_surface_close(&m.term, surface_id) do return
	buf: [SURFACE_MSG_MAX]u8
	_write(m, fmt.bprintf(buf[:], "\x1b]8400;6;%d\x1b\\\x1b]8400;8;%d\x1b\\", surface_id, m.term.focused_surface_id))
}

// model_resize_surface sizes child surface surface_id to cols × rows cells
// and width_px × height_px at scale_pct, and tells the program; false when
// it is not shown or nothing changed.
model_resize_surface :: proc(m: ^Terminal_Model, surface_id: u16, cols, rows: int, width_px, height_px: u32, scale_pct: u16) -> bool {
	s := terminal.terminal_surface_find(&m.term, surface_id)
	if s == nil || !s.visible do return false
	px_changed := s.width_px != width_px || s.height_px != height_px || s.scale_pct != scale_pct
	resized := terminal.terminal_surface_resize_grid(&s.grid, &s.damage, &s.parser, rows, cols)
	if !resized && !px_changed do return false
	s.cell_rect[2] = cols
	s.cell_rect[3] = rows
	s.width_px, s.height_px, s.scale_pct = width_px, height_px, scale_pct
	s.scroll_offset = clamp(s.scroll_offset, 0, s.grid.history_count)
	model_notify_surface_resize(m, surface_id, cols, rows)
	return true
}

// model_notify_surface_resize tells the program its surface is cols × rows
// and its last known pixel size (OSC 8400;9); an app that draws a bound
// image answers with a frame.
model_notify_surface_resize :: proc(m: ^Terminal_Model, surface_id: u16, cols, rows: int) {
	w, h: u32
	scale: u16
	if s := terminal.terminal_surface_find(&m.term, surface_id); s != nil do w, h, scale = s.width_px, s.height_px, s.scale_pct
	buf: [SURFACE_MSG_MAX]u8
	_write(m, format_surface_resize(buf[:], surface_id, cols, rows, w, h, scale))
}

// format_surface_resize writes the OSC 8400;9 resize notification: all six
// parameters when any pixel size or the scale is known.
format_surface_resize :: proc(buf: []u8, id: u16, cols, rows: int, w_px, h_px: u32, scale_pct: u16) -> string {
	if w_px > 0 || h_px > 0 || scale_pct > 0 {
		return fmt.bprintf(buf, "\x1b]8400;9;%d;%d;%d;%d;%d;%d\x1b\\", id, cols, rows, w_px, h_px, scale_pct)
	}
	return fmt.bprintf(buf, "\x1b]8400;9;%d;%d;%d\x1b\\", id, cols, rows)
}

// SURFACE_MSG_MAX: the longest OSC 8400 message the model writes.
SURFACE_MSG_MAX :: 96

@(private = "file")
_write :: proc(m: ^Terminal_Model, msg: string) {
	if m.hooks.write != nil do m.hooks.write(m.hooks.user, transmute([]u8)msg)
}
