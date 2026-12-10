package input_encode

// Mouse events -> the report a program asked for: tracking mode ?9/?1000/
// ?1002/?1003 decides which events are reported, the format (legacy X10 bytes,
// UTF-8 ?1005, SGR ?1006, urxvt ?1015, SGR-pixel ?1016) how.

import "core:fmt"
import parser "../parser"

Mouse_Kind :: enum u8 {
	Press,
	Release,
	Motion,
	Wheel_Up,
	Wheel_Down,
}

Mouse_Button :: enum u8 {
	Left   = 0,
	Middle = 1,
	Right  = 2,
	None   = 3, // motion with no button held
}

Mouse_Event :: struct {
	kind:   Mouse_Kind,
	button: Mouse_Button,
	mods:   Mods,   // Shift, Alt and Ctrl are reported; Super is not
	col:    int,    // 1-based cell
	row:    int,
	px:     int,    // 1-based pixel, SGR-pixel only
	py:     int,
}

Mouse_Modes :: struct {
	mode:   parser.Mouse_Tracking_Mode,
	format: parser.Mouse_Format,
}

mouse_modes :: proc(p: ^parser.Parser) -> Mouse_Modes {
	return {p.mouse_mode, p.mouse_format}
}

// Wheel_Route: where a wheel step goes. The one decision table for the GUI's
// wheel and the core's (termctl mouse scroll, send --scroll).
Wheel_Route :: enum u8 {
	View,   // main screen, no mouse tracking: the viewer scrolls its view into history
	Report, // the program tracks the mouse: a wheel report
	Keys,   // alternate screen under alternate scroll (?1007): cursor up/down
	None,   // alternate screen with ?1007 l: nothing
}

Wheel_Modes :: struct {
	mouse:            parser.Mouse_Tracking_Mode,
	alt_screen:       bool,
	alternate_scroll: bool,
}

wheel_modes :: proc(p: ^parser.Parser) -> Wheel_Modes {
	return {p.mouse_mode, p.in_alt_screen, p.alternate_scroll_mode}
}

// wheel_route follows xterm: mouse tracking wins; else alternateScroll
// (?1007) turns the wheel into cursor keys on the alternate screen only.
wheel_route :: proc(m: Wheel_Modes) -> Wheel_Route {
	if m.mouse != .None do return .Report
	if !m.alt_screen do return .View
	return .Keys if m.alternate_scroll else .None
}

// mouse_reports: the program's tracking mode wants this event.
mouse_reports :: proc(ev: Mouse_Event, mode: parser.Mouse_Tracking_Mode) -> bool {
	switch mode {
	case .None:         return false
	case .X10:          return ev.kind != .Release && ev.kind != .Motion // presses, wheel included
	case .Normal:       return ev.kind != .Motion
	case .Button_Event: return ev.kind != .Motion || ev.button != .None
	case .Any_Event:    return true
	}
	return false
}

// encode_mouse renders ev, or ok = false when the program does not want it.
encode_mouse :: proc(ev: Mouse_Event, modes: Mouse_Modes) -> (res: Encoded, ok: bool) {
	if !mouse_reports(ev, modes.mode) do return {}, false

	cb: int
	switch ev.kind {
	case .Wheel_Up:   cb = 64
	case .Wheel_Down: cb = 65
	case .Press, .Release, .Motion: cb = int(ev.button)
	}
	if ev.kind == .Motion do cb += 32
	// X10 compatibility mode (?9) reports the button only (ctlseqs: "Cb is
	// button−1"); the modifier bits belong to Normal tracking and up.
	if modes.mode != .X10 {
		if .Shift in ev.mods do cb += 4
		if .Alt in ev.mods do cb += 8
		if .Ctrl in ev.mods do cb += 16
	}

	final := 'm' if ev.kind == .Release else 'M'
	text: string
	switch modes.format {
	case .Sgr:
		text = fmt.bprintf(res.bytes[:], "\x1b[<%d;%d;%d%c", cb, ev.col, ev.row, final)
	case .Sgr_Pixel:
		text = fmt.bprintf(res.bytes[:], "\x1b[<%d;%d;%d%c", cb, ev.px, ev.py, final)
	case .Urxvt:
		if ev.kind == .Release do cb = 3 + (cb & 28)
		text = fmt.bprintf(res.bytes[:], "\x1b[%d;%d;%dM", cb + 32, ev.col, ev.row)
	case .X10, .Utf8:
		if ev.kind == .Release do cb = 3 + (cb & 28)
		utf8 := modes.format == .Utf8
		res.bytes[0], res.bytes[1], res.bytes[2] = 0x1b, '[', 'M'
		n := 3
		n = _mouse_put_code(res.bytes[:], n, cb + 32, utf8)
		n = _mouse_put_position(res.bytes[:], n, ev.col, utf8)
		n = _mouse_put_position(res.bytes[:], n, ev.row, utf8)
		res.len = n
		return res, true
	}
	res.len = len(text)
	return res, true
}

// X10-form limits, xterm 413 button.c: MOUSE_LIMIT 255 - 32, and under ?1005
// EXT_MOUSE_LIMIT 2047 - 32 with UTF-8 from EXT_MOUSE_START 127 - 32 (0-based).
@(private = "file") MOUSE_LIMIT     :: 255 - 32
@(private = "file") EXT_MOUSE_LIMIT :: 2047 - 32
@(private = "file") EXT_MOUSE_START :: 127 - 32

// _mouse_put_position writes a 1-based position as xterm's EmitMousePosition
// does: clamped to the limit, the limit itself sent as NUL ("a past-end
// marker"), else 32 + position, two-byte UTF-8 under ?1005 from 95 up.
@(private = "file")
_mouse_put_position :: proc(buf: []u8, n: int, pos: int, utf8: bool) -> int {
	limit := EXT_MOUSE_LIMIT if utf8 else MOUSE_LIMIT
	v := clamp(pos - 1, 0, limit)
	if v == limit {
		buf[n] = 0
		return n + 1
	}
	if utf8 && v >= EXT_MOUSE_START do return _mouse_put_utf8(buf, n, v + 32 + 1)
	buf[n] = u8(32 + v + 1)
	return n + 1
}

// _mouse_put_code writes Cb (already + 32), two-byte UTF-8 under ?1005 from
// 128 up (xterm EmitButtonCode).
@(private = "file")
_mouse_put_code :: proc(buf: []u8, n: int, code: int, utf8: bool) -> int {
	if utf8 && code >= 128 do return _mouse_put_utf8(buf, n, code)
	buf[n] = u8(clamp(code, 32, 255))
	return n + 1
}

@(private = "file")
_mouse_put_utf8 :: proc(buf: []u8, n: int, v: int) -> int {
	buf[n], buf[n + 1] = u8(0xC0 + (v >> 6)), u8(0x80 + (v & 0x3F))
	return n + 2
}
