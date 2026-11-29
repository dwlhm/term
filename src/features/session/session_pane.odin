package feature_session

import "core:fmt"
import terminal "../../core/terminal"
import damage "../../core/terminal/damage"
import grid "../../core/terminal/grid"
import parser "../../core/terminal/parser"
import ss "../../../packages/state_sync"

// session_pane_parts returns the active Grid, Damage_Tracker, and Parser for a
// specific surface within `sess` (`surface_id == 0` selects Root).
session_pane_parts :: proc(
	sess: ^Terminal_Session,
	surface_id: u16,
) -> (^grid.Grid, ^damage.Damage_Tracker, ^parser.Parser) {
	if sess == nil do return nil, nil, nil
	return terminal.terminal_surface_parts(&sess.term, surface_id)
}

session_pane_key_modes :: proc(sess: ^Terminal_Session, surface_id: u16) -> (app_cursor: bool, kitty_flags: u8, ok: bool) {
	_, _, p := session_pane_parts(sess, surface_id)
	if p == nil do return false, 0, false
	return p.cursor_key_mode, parser.parser_kitty_keyboard_flags(p), true
}

// session_pane_scroll_offset returns a pointer to the scrollback offset for
// `surface_id` within `sess`.
session_pane_scroll_offset :: proc(sess: ^Terminal_Session, surface_id: u16) -> ^int {
	if sess == nil do return nil
	if surface_id != 0 {
		if s := terminal.terminal_surface_find(&sess.term, surface_id); s != nil {
			return &s.scroll_offset
		}
	}
	return &sess.scroll_offset
}

// session_focus_pane updates the focused surface on `sess` and notifies the
// host program via `OSC 8400;8;<id>` when child surfaces exist.
session_focus_pane :: proc(sess: ^Terminal_Session, surface_id: u16) {
	if sess == nil || sess.term.focused_surface_id == surface_id do return
	if sess.sync != nil {
		// The core focuses its surface and tells the program; the frames bring it back.
		sess.term.focused_surface_id = surface_id
		_ = session_send_input(sess, 0, ss.Surface_Input{op = .Focus, id = ss.Grid_Id(surface_id)})
		return
	}
	prev := sess.term.focused_surface_id
	sess.term.focused_surface_id = surface_id
	if len(sess.term.surfaces) > 0 || prev != 0 {
		buf: [48]u8
		msg := fmt.bprintf(buf[:], "\x1b]8400;8;%d\x1b\\", surface_id)
		session_write(sess, transmute([]u8)msg)
	}
}

// session_close_pane closes a child surface (`surface_id > 0`) inside `sess`.
session_close_pane :: proc(sess: ^Terminal_Session, surface_id: u16) {
	if sess == nil || surface_id == 0 do return
	if session_send_input(sess, 0, ss.Surface_Input{op = .Close, id = ss.Grid_Id(surface_id)}) do return
	if terminal.terminal_surface_close(&sess.term, surface_id) {
		buf: [64]u8
		msg := fmt.bprintf(buf[:], "\x1b]8400;6;%d\x1b\\\x1b]8400;8;%d\x1b\\", surface_id, sess.term.focused_surface_id)
		session_write(sess, transmute([]u8)msg)
	}
}

// format_surface_resize writes the OSC 8400;9 resize notification sequence.
// When width_px, height_px, or scale_pct are non-zero, it includes all 6 parameters.
format_surface_resize :: proc(buf: []u8, id: u16, cols, rows: int, w_px, h_px: u32, scale_pct: u16) -> string {
	if w_px > 0 || h_px > 0 || scale_pct > 0 {
		return fmt.bprintf(buf, "\x1b]8400;9;%d;%d;%d;%d;%d;%d\x1b\\", id, cols, rows, w_px, h_px, scale_pct)
	}
	return fmt.bprintf(buf, "\x1b]8400;9;%d;%d;%d\x1b\\", id, cols, rows)
}

// session_resize_pane resizes the target pane (`0` = Root PTY + grid, `>0` =
// child surface grid + `OSC 8400;9` resize notification).
session_resize_pane :: proc(
	sess: ^Terminal_Session,
	surface_id: u16,
	cols, rows: u16,
	xpixel: u16 = 0,
	ypixel: u16 = 0,
	width_px: u32 = 0,
	height_px: u32 = 0,
	scale_pct: u16 = 0,
) -> bool {
	if sess == nil do return false
	c := max(1, int(cols))
	r := max(1, int(rows))
	if surface_id == 0 {
		cw := int(xpixel) / c if xpixel > 0 else sess.term.parser.cell_w
		ch := int(ypixel) / r if ypixel > 0 else sess.term.parser.cell_h
		if c != sess.term.cols || r != sess.term.rows ||
		   sess.term.grid.col_count != c || sess.term.grid.row_count != r ||
		   cw != sess.term.parser.cell_w || ch != sess.term.parser.cell_h {
			session_resize(sess, u16(c), u16(r), xpixel, ypixel)
			return true
		}
		return false
	}
	return _resize_surface(sess, surface_id, c, r, width_px, height_px, scale_pct)
}

@(private = "file")
_resize_surface :: proc(sess: ^Terminal_Session, surface_id: u16, c, r: int, width_px, height_px: u32, scale_pct: u16) -> bool {
	s := terminal.terminal_surface_find(&sess.term, surface_id)
	if s == nil || !s.visible do return false
	px_changed := s.width_px != width_px || s.height_px != height_px || s.scale_pct != scale_pct
	grid_changed := s.grid.col_count != c || s.grid.row_count != r
	if !grid_changed && !px_changed do return false
	if sess.sync != nil {
		s.width_px = width_px
		s.height_px = height_px
		s.scale_pct = scale_pct
		return session_send_input(sess, 0, ss.Surface_Input{
			op = .Resize,
			id = ss.Grid_Id(surface_id),
			cols = u16(c),
			rows = u16(r),
			width_px = width_px,
			height_px = height_px,
			scale_pct = scale_pct,
		})
	}
	resized := terminal.terminal_surface_resize_grid(&s.grid, &s.damage, &s.parser, r, c)
	if resized || px_changed {
		s.cell_rect[2] = c
		s.cell_rect[3] = r
		s.width_px = width_px
		s.height_px = height_px
		s.scale_pct = scale_pct
		s.scroll_offset = clamp(s.scroll_offset, 0, s.grid.history_count)
		session_notify_surface_resize(sess, surface_id, c, r)
		return true
	}
	return false
}

// session_notify_surface_resize tells the app its surface is `cols` x `rows`
// and its last known pixel size (`OSC 8400;9`); an app that draws a bound
// image answers by sending a frame.
session_notify_surface_resize :: proc(sess: ^Terminal_Session, surface_id: u16, cols, rows: int) {
	w, h: u32
	scale: u16
	if s := terminal.terminal_surface_find(&sess.term, surface_id); s != nil do w, h, scale = s.width_px, s.height_px, s.scale_pct
	buf: [96]u8
	msg := format_surface_resize(buf[:], surface_id, cols, rows, w, h, scale)
	session_write(sess, transmute([]u8)msg)
}
