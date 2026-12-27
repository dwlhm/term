package vt

import cell "cell"
import grid "grid"
import parser "parser"

_paint_surface_vt :: proc(t: ^Terminal, g: ^grid.Grid, p: ^parser.Parser, out: ^[dynamic]u8, pen: ^Paint_Pen) {
	sc := parser.parser_saved_cursor(p, p.in_alt_screen)
	if sc.saved do _paint_saved_cursor(t, g, sc^, out, pen)
	if p.scroll_top != 0 || p.scroll_bottom != g.row_count - 1 {
		_paint_csi_int(out, "", p.scroll_top + 1, ";")
		_paint_int(out, p.scroll_bottom + 1)
		_paint_str(out, "r")
	}
	if p.declrmm {
		_paint_dec_mode(out, 69, true)
		if p.scroll_left != 0 || p.scroll_right != g.col_count - 1 {
			_paint_csi_int(out, "", p.scroll_left + 1, ";")
			_paint_int(out, p.scroll_right + 1)
			_paint_str(out, "s")
		}
	}
	_paint_dec_mode(out, 6, p.origin_mode)
	_paint_dec_mode(out, 7, p.autowrap)
	_paint_surface_cursor(t, g, p, out, pen)
	// IRM after the last printed cell (the cursor may reprint one): DECSTR in
	// the preamble left the receiver in replace mode.
	if p.insert_mode do _paint_str(out, "\x1b[4h")
}

_paint_surface_cursor :: proc(t: ^Terminal, g: ^grid.Grid, p: ^parser.Parser, out: ^[dynamic]u8, pen: ^Paint_Pen) {
	row := p.cursor.row - p.scroll_top if p.origin_mode else p.cursor.row
	left_base := p.scroll_left if (p.origin_mode && p.declrmm) else 0
	col := p.cursor.col
	g_row := grid.grid_get_row(g, p.cursor.row)
	right_col := p.scroll_right if (p.declrmm && col <= p.scroll_right) else len(g_row.cells) - 1 if g_row != nil else 0
	if !p.cursor.pending_wrap || !p.autowrap || g_row == nil || col >= len(g_row.cells) || col != right_col {
		_paint_cup(out, row + 1, col - left_base + 1)
		return
	}
	if col > 0 && .Wide_Continuation in g_row.cells[col].flags do col -= 1
	_paint_cup(out, row + 1, col - left_base + 1)
	_paint_cell(t, g_row, col, out, pen)
}

// _paint_saved_cursor fills the receiver's DECSC slot of the screen it is on
// with `sc`: it puts in effect what DECSC saves, saves it with ESC 7, then
// leaves DECOM reset and ASCII charsets behind for the rest of the paint. The
// receiver must have no margins, DECOM reset and autowrap on. A pending SS2/SS3
// is not replayed: nothing but a print could cancel it in the receiver.
_paint_saved_cursor :: proc(t: ^Terminal, g: ^grid.Grid, sc: parser.Saved_Cursor, out: ^[dynamic]u8, pen: ^Paint_Pen) {
	if sc.origin_mode do _paint_dec_mode(out, 6, true)
	g_row := grid.grid_get_row(g, sc.row)
	if sc.pending_wrap && g_row != nil && sc.col == len(g_row.cells) - 1 {
		// Reprinting the last cell puts the receiver in the same last-column state.
		col := sc.col
		if col > 0 && .Wide_Continuation in g_row.cells[col].flags do col -= 1
		_paint_cup(out, sc.row + 1, col + 1)
		_paint_cell(t, g_row, col, out, pen)
	} else {
		_paint_cup(out, sc.row + 1, sc.col + 1)
	}
	_paint_set_pen(t, out, pen, _paint_pen_of(sc.fg, sc.bg, sc.style, sc.flags, sc.direct_color, pen.link))
	_paint_charset_state(out, sc.charsets, sc.gl, 0)
	_paint_str(out, "\x1b7")
	if sc.origin_mode do _paint_dec_mode(out, 6, false)
	if sc.gl != 0 || sc.charsets != parser.SAVED_CURSOR_POWER_ON.charsets {
		_paint_str(out, "\x1b(B\x1b)B\x1b*B\x1b+B\x0f")
	}
}

_paint_vt_pen :: proc(t: ^Terminal, p: ^parser.Parser) -> Paint_Pen {
	c := &p.cursor
	return _paint_pen_of(c.active_fg, c.active_bg, c.active_style, c.active_flags, c.direct_color, p.active_link)
}

// _paint_pen_of is the pen a parser's SGR state (or a saved one) writes with.
_paint_pen_of :: proc(fg, bg: u8, style: cell.Style_Flags, flags: cell.Cell_Flags, direct_color: cell.Direct_Color, link: u16) -> Paint_Pen {
	flags := flags
	if direct_color.has_fg || direct_color.has_bg do flags += {.Has_Direct_Color}
	if link != 0 do flags += {.Has_Hyperlink}
	dc := direct_color
	dc.link_id = link
	return _paint_pen_of_cell(cell.Semantic_Cell{fg = fg, bg = bg, style = style, flags = flags}, dc)
}

_paint_surfaces_splits_init :: proc(t: ^Terminal, out: ^[dynamic]u8) {
	if len(t.surfaces) == 0 do return
	for i in 0 ..< len(t.surfaces) {
		s := &t.surfaces[i]
		if s.kind != .Split do continue
		_paint_str(out, "\x1b]8400;2;")
		_paint_int(out, int(s.id))
		_paint_str(out, ";")
		_paint_int(out, int(s.parent_id))
		_paint_str(out, ";")
		_paint_int(out, int(s.split_dir))
		_paint_str(out, ";")
		_paint_int(out, s.split_ratio)
		_paint_str(out, ";0\x1b\\")
		if !s.visible {
			_paint_str(out, "\x1b]8400;5;")
			_paint_int(out, int(s.id))
			_paint_str(out, ";0\x1b\\")
		}
	}
	_paint_str(out, "\x1b]8400;1;0\x07\x1b[H")
}

_paint_popup_init :: proc(s: ^Terminal_Surface, out: ^[dynamic]u8) {
	_paint_str(out, "\x1b]8400;3;")
	_paint_int(out, int(s.id))
	_paint_str(out, ";")
	_paint_int(out, s.req_w)
	_paint_str(out, ";")
	_paint_int(out, s.req_h)
	_paint_str(out, ";")
	_paint_int(out, int(s.anchor))
	_paint_str(out, ";")
	_paint_int(out, s.req_x)
	_paint_str(out, ";")
	_paint_int(out, s.req_y)
	_paint_str(out, ";")
	_paint_int(out, s.z)
	_paint_str(out, ";")
	_paint_int(out, int(s.chrome))
	_paint_str(out, ";0;")
	if s.title_len > 0 {
		_paint_base64(out, s.title_buf[:s.title_len])
	}
	_paint_str(out, ";1" if s.resizable else ";0")
	_paint_str(out, ";1" if s.accept_input else ";0")
	_paint_str(out, "\x1b\\")
	if !s.visible {
		_paint_str(out, "\x1b]8400;5;")
		_paint_int(out, int(s.id))
		_paint_str(out, ";0\x1b\\")
	}
}

// _paint_surface_bind re-binds a surface's image after the surfaces exist and
// after _paint_kitty: the bind pins the id, so it is also right when the pixels
// were skipped and the app sends a frame later.
_paint_surface_bind :: proc(s: ^Terminal_Surface, out: ^[dynamic]u8) {
	if s.image_id == 0 do return
	_paint_str(out, "\x1b]8400;10;")
	_paint_int(out, int(s.id))
	_paint_str(out, ";")
	_paint_int(out, int(s.image_id))
	_paint_str(out, ";")
	_paint_int(out, int(s.fit))
	_paint_str(out, "\x1b\\")
}

_paint_surfaces_content :: proc(t: ^Terminal, out: ^[dynamic]u8, pen: ^Paint_Pen) {
	if len(t.surfaces) == 0 do return
	for i in 0 ..< len(t.surfaces) {
		s := &t.surfaces[i]
		if s.kind == .Popup do _paint_popup_init(s, out)
		_paint_str(out, "\x1b]8400;1;")
		_paint_int(out, int(s.id))
		_paint_str(out, "\x07\x1b[H")
		_paint_set_pen(t, out, pen, PAINT_PEN_DEFAULT)
		_paint_lines(t, &s.grid, 0, s.grid.row_count, out, pen)
		_paint_surface_vt(t, &s.grid, &s.parser, out, pen)
		_paint_set_pen(t, out, pen, _paint_vt_pen(t, &s.parser))
		_paint_input_modes(&s.parser, out)
		_paint_cursor_style(&s.parser, out)
		_paint_charsets(&s.parser, out)
	}
	if t.focused_surface_id != 0 {
		_paint_str(out, "\x1b]8400;4;")
		_paint_int(out, int(t.focused_surface_id))
		_paint_str(out, "\x1b\\")
	}
	for &s in t.surfaces do _paint_surface_bind(&s, out)
	_paint_str(out, "\x1b]8400;1;")
	_paint_int(out, int(t.active_surface_id))
	_paint_str(out, "\x07")
	_, _, active_p := terminal_surface_parts(t, t.active_surface_id)
	_paint_set_pen(t, out, pen, _paint_vt_pen(t, active_p))
}
