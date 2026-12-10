package term

// Terminal Open Mouse & Focus Protocol Encoder (XTerm / SGR 1006 / SGR-Pixel 1016)
// Part of Tier 3 Application Shell (src/app/term/*).

import "vendor:sdl3"

import cursor "../../../packages/vt/cursor"
import ie "../../../packages/vt/input_encode"
import ss "../../../packages/state_sync"
import sess_feat "../../features/session"

Mouse_Event_Kind :: enum {
	Press,
	Release,
	Motion,
	Wheel,
}

// mouse_protocol_should_handle returns true if mouse tracking is active on the pane
// and the user is NOT holding Shift (universal Shift-bypass convention).
mouse_protocol_should_handle :: proc(sess: ^sess_feat.Terminal_Session, is_shift: bool, surface_id: u16 = 0) -> bool {
	if sess == nil || is_shift do return false
	_, _, p := sess_feat.session_pane_parts(sess, surface_id)
	return p != nil && p.mouse_mode != .None
}

// mouse_protocol_wheel_to_program: the wheel goes to the program (the core
// encodes it) unless ie.wheel_route, the table termctl mouse scroll shares,
// leaves it to the view. Shift on the main screen keeps the wheel for the
// view even when the program tracks the mouse, as it keeps clicks for
// selection (mouse_protocol_should_handle).
mouse_protocol_wheel_to_program :: proc(m: ie.Wheel_Modes, is_shift: bool) -> bool {
	if ie.wheel_route(m) == .View do return false
	return !is_shift || m.alt_screen
}

// mouse_protocol_event maps a window mouse event onto the pane's cells; the
// core encodes it the way the pane's program asked for (D7).
mouse_protocol_event :: proc(
	sess: ^sess_feat.Terminal_Session,
	kind: Mouse_Event_Kind,
	button: u8,
	pixel_x, pixel_y: f32,
	pane_rect: [4]f32,
	cell_w, cell_h: f32,
	pad_x, pad_y: f32,
	wheel_y: f32 = 0.0,
	is_shift: bool = false,
	is_alt: bool = false,
	is_ctrl: bool = false,
	surface_id: u16 = 0,
) -> (ev: ie.Mouse_Event, ok: bool) {
	if sess == nil do return {}, false
	g, _, p := sess_feat.session_pane_parts(sess, surface_id)
	if g == nil || p == nil do return {}, false
	rel_x := max(0.0, pixel_x - pane_rect[0] - pad_x)
	rel_y := max(0.0, pixel_y - pane_rect[1] - pad_y)
	c0 := int(rel_x / max(1.0, cell_w))
	r0 := int(rel_y / max(1.0, cell_h))
	ev = ie.Mouse_Event{
		button = _mouse_button(button),
		col    = clamp(c0 + 1, 1, max(1, g.col_count)),
		row    = clamp(r0 + 1, 1, max(1, g.row_count)),
		px     = int(rel_x) + 1,
		py     = int(rel_y) + 1,
	}
	switch kind {
	case .Press:   ev.kind = .Press
	case .Release: ev.kind = .Release
	case .Motion:  ev.kind = .Motion
	case .Wheel:
		if wheel_y == 0.0 do return {}, false
		ev.kind = .Wheel_Up if wheel_y > 0.0 else .Wheel_Down
	}
	if is_shift do ev.mods += {.Shift}
	if is_alt do ev.mods += {.Alt}
	if is_ctrl do ev.mods += {.Ctrl}
	return ev, true
}

@(private = "file")
_mouse_button :: proc(button: u8) -> ie.Mouse_Button {
	switch button {
	case sdl3.BUTTON_LEFT:   return .Left
	case sdl3.BUTTON_MIDDLE: return .Middle
	case sdl3.BUTTON_RIGHT:  return .Right
	}
	return .None
}

// mouse_protocol_report_focus tells the pane's program it gained or lost
// focus; the core reports it only under DECSET 1004.
mouse_protocol_report_focus :: proc(sess: ^sess_feat.Terminal_Session, gained: bool, surface_id: u16 = 0) {
	_ = sess_feat.session_send_input(sess, surface_id, ss.Focus_Input{focused = gained})
}

_cached_sdl_cursors:             [cursor.Mouse_Cursor]^sdl3.Cursor
_active_mouse_cursor:             cursor.Mouse_Cursor = .Default
_active_mouse_cursor_initialized: bool = false

// app_set_mouse_cursor applies a platform-neutral Mouse_Cursor with steady-state zero allocation caching.
app_set_mouse_cursor :: proc(cur: cursor.Mouse_Cursor) {
	if _active_mouse_cursor_initialized && _active_mouse_cursor == cur {
		return
	}

	sdl_sys: sdl3.SystemCursor = .DEFAULT
	switch cur {
	case .Default:     sdl_sys = .DEFAULT
	case .Text:        sdl_sys = .TEXT
	case .Pointer:     sdl_sys = .POINTER
	case .Col_Resize:  sdl_sys = .EW_RESIZE
	case .Row_Resize:  sdl_sys = .NS_RESIZE
	case .Crosshair:   sdl_sys = .CROSSHAIR
	case .Move:        sdl_sys = .MOVE
	case .Not_Allowed: sdl_sys = .NOT_ALLOWED
	case .Wait:        sdl_sys = .WAIT
	}

	c := _cached_sdl_cursors[cur]
	if c == nil {
		c = sdl3.CreateSystemCursor(sdl_sys)
		_cached_sdl_cursors[cur] = c
	}

	if c != nil {
		_ = sdl3.SetCursor(c)
	}

	_active_mouse_cursor = cur
	_active_mouse_cursor_initialized = true
}

// app_cleanup_mouse_cursors destroys all allocated system cursor handles during teardown.
app_cleanup_mouse_cursors :: proc() {
	for &c in _cached_sdl_cursors {
		if c != nil {
			sdl3.DestroyCursor(c)
			c = nil
		}
	}
	_active_mouse_cursor_initialized = false
}

// mouse_protocol_update_system_cursor maps OSC 22 cursor shape to neutral Mouse_Cursor.
mouse_protocol_update_system_cursor :: proc(shape: string) {
	cur: cursor.Mouse_Cursor = .Default
	switch shape {
	case "default":                                         cur = .Default
	case "pointer":                                         cur = .Pointer
	case "crosshair":                                       cur = .Crosshair
	case "col-resize", "ew-resize", "e-resize", "w-resize": cur = .Col_Resize
	case "row-resize", "ns-resize", "n-resize", "s-resize": cur = .Row_Resize
	case "move":                                            cur = .Move
	case "not-allowed":                                     cur = .Not_Allowed
	case "wait":                                            cur = .Wait
	case "text", "ibeam":                                   cur = .Text
	case:                                                   cur = .Default
	}
	app_set_mouse_cursor(cur)
}
