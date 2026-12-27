package feature_session

import terminal "../../../packages/vt"
import damage "../../../packages/vt/damage"
import grid "../../../packages/vt/grid"
import parser "../../../packages/vt/parser"
import ie "../../../packages/vt/input_encode"
import ss "../../../packages/state_sync"
import hl "../../../packages/headless"

// session_pane_parts returns the active Grid, Damage_Tracker, and Parser for a
// specific surface within `sess` (`surface_id == 0` selects Root).
session_pane_parts :: proc(
	sess: ^Terminal_Session,
	surface_id: u16,
) -> (^grid.Grid, ^damage.Damage_Tracker, ^parser.Parser) {
	if sess == nil do return nil, nil, nil
	return terminal.terminal_surface_parts(&sess.term, surface_id)
}

session_pane_key_modes :: proc(sess: ^Terminal_Session, surface_id: u16) -> (modes: ie.Key_Modes, ok: bool) {
	_, _, p := session_pane_parts(sess, surface_id)
	if p == nil do return {}, false
	return ie.key_modes(p), true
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

// session_pane_takes_input: false for a popup whose program asked for no input
// (OSC 8400;3 accept_input = 0). It never gets the focus, keys or mouse.
session_pane_takes_input :: proc(sess: ^Terminal_Session, surface_id: u16) -> bool {
	if sess == nil do return true
	s := terminal.terminal_surface_find(&sess.term, surface_id)
	return s == nil || s.kind != .Popup || s.accept_input
}

// session_focus_pane focuses a surface: a viewer asks the core, whose
// frames bring it back; a session that parses its program's output focuses
// it in its model, which tells the program.
session_focus_pane :: proc(sess: ^Terminal_Session, surface_id: u16) {
	if sess == nil || sess.term.focused_surface_id == surface_id do return
	if sess.sync == nil {
		hl.model_focus_surface(sess, surface_id)
		return
	}
	sess.term.focused_surface_id = surface_id
	_ = session_send_input(sess, 0, ss.Surface_Input{op = .Focus, id = ss.Grid_Id(surface_id)})
}

// session_close_pane closes a child surface (surface_id > 0) inside sess.
session_close_pane :: proc(sess: ^Terminal_Session, surface_id: u16) {
	if sess == nil || surface_id == 0 do return
	if session_send_input(sess, 0, ss.Surface_Input{op = .Close, id = ss.Grid_Id(surface_id)}) do return
	hl.model_close_surface(sess, surface_id)
}

// session_resize_pane resizes the target pane (0 = the root: PTY and grid;
// > 0 = a child surface's grid, which its program is told).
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
	c, r := max(1, int(cols)), max(1, int(rows))
	if surface_id == 0 {
		if !hl.model_root_differs(sess, c, r, int(xpixel), int(ypixel)) do return false
		session_resize(sess, u16(c), u16(r), xpixel, ypixel)
		return true
	}
	if sess.sync == nil do return hl.model_resize_surface(sess, surface_id, c, r, width_px, height_px, scale_pct)
	s := terminal.terminal_surface_find(&sess.term, surface_id)
	if s == nil || !s.visible do return false
	if s.grid.col_count == c && s.grid.row_count == r && s.width_px == width_px && s.height_px == height_px && s.scale_pct == scale_pct do return false
	s.width_px, s.height_px, s.scale_pct = width_px, height_px, scale_pct
	return session_send_input(sess, 0, ss.Surface_Input{
		op = .Resize, id = ss.Grid_Id(surface_id), cols = u16(c), rows = u16(r),
		width_px = width_px, height_px = height_px, scale_pct = scale_pct,
	})
}
