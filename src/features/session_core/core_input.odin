package feature_session_core

// The single input encoder (D7, SS41): every client's semantic input and every
// automation act become program bytes here, for the modes the session's
// program asked for.

import "core:unicode/utf8"
import ss "../../../packages/state_sync"
import terminal "../../core/terminal"
import ie "../../core/terminal/input_encode"

// core_encode_input appends in's bytes for t's program to out. .Unsupported
// when the program did not ask for it (a mouse report without tracking, a
// focus report without ?1004, a wheel with neither mouse tracking nor the
// alternate screen, which the client scrolls itself); out is then unchanged.
// A resize or a surface action is no program input: the attach applies it.
core_encode_input :: proc(t: ^terminal.Terminal, input: ss.Input, out: ^[dynamic]u8) -> ss.Error {
	switch e in input {
	case ie.Key_Event:
		return _encode_key(t, e, out)
	case ie.Mouse_Event:
		enc, ok := ie.encode_mouse(e, ie.mouse_modes(&t.parser))
		if !ok do return .Unsupported
		append(out, ..enc.bytes[:enc.len])
	case ss.Wheel_Input:
		return _encode_wheel(t, e, out)
	case ss.Paste_Input:
		if len(e.text) > ss.INPUT_MAX_BYTES do return .Bad_Input
		ie.encode_paste(e.text, t.parser.bracketed_paste, out)
	case ss.Focus_Input:
		if !t.parser.report_focus do return .Unsupported
		append(out, "\x1b[I" if e.focused else "\x1b[O")
	case ss.Raw_Input:
		return core_raw_filter(t, e.bytes, out)
	case ss.Resize_Input, ss.Surface_Input:
		return .Unsupported // applied by the attach, not typed (core_sync.odin)
	}
	return .None
}

core_key_modes :: proc(t: ^terminal.Terminal) -> ie.Key_Modes {
	return {app_cursor = t.parser.cursor_key_mode, kitty_flags = terminal.terminal_kitty_keyboard_flags(t)}
}

// _encode_key: a key with no escape form is typed text when it is a character
// with at most Shift, and silent when it is a release the program did not ask
// to hear about.
@(private = "file")
_encode_key :: proc(t: ^terminal.Terminal, ev: ie.Key_Event, out: ^[dynamic]u8) -> ss.Error {
	if enc, ok := ie.encode_key(ev, core_key_modes(t)); ok {
		append(out, ..enc.bytes[:enc.len])
		return .None
	}
	if ev.kind == .Release do return .None
	if ev.key != .Char || ev.mods - {.Shift} != {} do return .Unsupported
	ch := ev.char
	if .Shift in ev.mods && ch >= 'a' && ch <= 'z' do ch -= 'a' - 'A'
	b, n := utf8.encode_rune(ch)
	append(out, ..b[:n])
	return .None
}

// _encode_wheel: wheel steps go to a program that tracks the mouse as wheel
// reports and to an alternate-screen program as arrow keys.
@(private = "file")
_encode_wheel :: proc(t: ^terminal.Terminal, w: ss.Wheel_Input, out: ^[dynamic]u8) -> ss.Error {
	steps := abs(int(w.steps))
	if t.parser.mouse_mode != .None {
		ev := ie.Mouse_Event{kind = .Wheel_Up if w.steps > 0 else .Wheel_Down, button = .None, mods = w.mods, col = w.col, row = w.row, px = w.px, py = w.py}
		for _ in 0 ..< steps {
			enc, ok := ie.encode_mouse(ev, ie.mouse_modes(&t.parser))
			if !ok do return .Unsupported
			append(out, ..enc.bytes[:enc.len])
		}
		return .None
	}
	if !t.parser.in_alt_screen do return .Unsupported
	key := ie.Key_Event{key = .Up if w.steps > 0 else .Down, kind = .Press}
	for _ in 0 ..< steps do _ = _encode_key(t, key, out)
	return .None
}
