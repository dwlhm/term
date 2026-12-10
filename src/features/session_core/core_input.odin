package feature_session_core

// The single input encoder (D7, SS41): every client's semantic input and every
// automation act become program bytes here, for the modes the session's
// program asked for.

import "core:unicode/utf8"
import ss "../../../packages/state_sync"
import terminal "../../../packages/vt"
import parser "../../../packages/vt/parser"
import ie "../../../packages/vt/input_encode"

// core_encode_input appends in's bytes to out for the program reading the
// grid whose parser (modes) p is: the main screen or an OSC 8400 surface. .Unsupported
// when the program did not ask for it (a mouse report without tracking that
// is no click in a prompt asking for click events, a
// focus report without ?1004, a wheel with neither mouse tracking nor the
// alternate screen under ?1007, which the client scrolls itself); out is then
// unchanged.
// A resize or a surface action is no program input: the attach applies it.
core_encode_input :: proc(p: ^parser.Parser, input: ss.Input, out: ^[dynamic]u8) -> ss.Error {
	switch e in input {
	case ie.Key_Event:
		return _encode_key(p, e, out)
	case ie.Mouse_Event:
		enc, ok := ie.encode_mouse(e, ie.mouse_modes(p))
		// Not tracked: a click in a prompt that asked for click events.
		if !ok && p.mouse_mode == .None do enc, ok = ie.encode_prompt_click(e, ie.prompt_click_modes(p))
		if !ok do return .Unsupported
		append(out, ..enc.bytes[:enc.len])
	case ss.Wheel_Input:
		return _encode_wheel(p, e, out)
	case ss.Paste_Input:
		if len(e.text) > ss.INPUT_MAX_BYTES do return .Bad_Input
		ie.encode_paste(e.text, p.bracketed_paste, out)
	case ss.Focus_Input:
		if !p.report_focus do return .Unsupported
		append(out, "\x1b[I" if e.focused else "\x1b[O")
	case ss.Raw_Input:
		return core_raw_filter(p, e.bytes, out)
	case ss.Resize_Input, ss.Surface_Input:
		return .Unsupported // applied by the attach, not typed (core_sync.odin)
	}
	return .None
}

// core_input_for appends in's bytes for the program reading grid of t (0 =
// the main screen; an OSC 8400 surface gets them wrapped in OSC 8400;7).
// .Unsupported for a surface that is gone.
core_input_for :: proc(t: ^terminal.Terminal, grid: ss.Grid_Id, input: ss.Input, out: ^[dynamic]u8) -> ss.Error {
	if grid == 0 do return core_encode_input(&t.parser, input, out)
	surf := terminal.terminal_surface_find(t, u16(grid))
	if surf == nil do return .Unsupported
	raw := make([dynamic]u8, context.temp_allocator)
	core_encode_input(&surf.parser, input, &raw) or_return
	terminal.terminal_surface_input_append(out, u16(grid), raw[:])
	return .None
}

core_key_modes :: proc(p: ^parser.Parser, kitty_super_keys: bool = false) -> ie.Key_Modes {
	m := ie.key_modes(p)
	m.kitty_super_keys = kitty_super_keys
	return m
}

// _encode_key: a key with no escape form is typed text when it is a character
// (a keypad key types its character) with at most Shift and the locks (Caps
// Lock or Shift makes a letter uppercase, not both), and silent when it is a
// release the program did not ask to hear about.
@(private = "file")
_encode_key :: proc(p: ^parser.Parser, key: ie.Key_Event, out: ^[dynamic]u8) -> ss.Error {
	if enc, ok := ie.encode_key(key, core_key_modes(p, key.kitty_super_keys)); ok {
		append(out, ..enc.bytes[:enc.len])
		return .None
	}
	ev := ie.keypad_equivalent(key)
	if ev.kind == .Release do return .None
	if ev.key != .Char || ev.mods - {.Shift} - ie.LOCK_MODS != {} do return .Unsupported
	ch := ev.char
	if (.Shift in ev.mods) != (.Caps_Lock in ev.mods) && ch >= 'a' && ch <= 'z' do ch -= 'a' - 'A'
	b, n := utf8.encode_rune(ch)
	append(out, ..b[:n])
	return .None
}

// _encode_wheel: wheel steps go where ie.wheel_route sends them: wheel reports
// to a program that tracks the mouse, arrow keys to an alternate-screen
// program under alternate scroll (?1007), else nowhere (.Unsupported).
@(private = "file")
_encode_wheel :: proc(p: ^parser.Parser, w: ss.Wheel_Input, out: ^[dynamic]u8) -> ss.Error {
	steps := abs(int(w.steps))
	switch ie.wheel_route(ie.wheel_modes(p)) {
	case .View, .None:
		return .Unsupported
	case .Report:
		ev := ie.Mouse_Event{kind = .Wheel_Up if w.steps > 0 else .Wheel_Down, button = .None, mods = w.mods, col = w.col, row = w.row, px = w.px, py = w.py}
		for _ in 0 ..< steps {
			enc, ok := ie.encode_mouse(ev, ie.mouse_modes(p))
			if !ok do return .Unsupported
			append(out, ..enc.bytes[:enc.len])
		}
	case .Keys:
		key := ie.Key_Event{key = .Up if w.steps > 0 else .Down, kind = .Press}
		for _ in 0 ..< steps do _ = _encode_key(p, key, out)
	}
	return .None
}
