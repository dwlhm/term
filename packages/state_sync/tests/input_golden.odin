package state_sync_tests

// The frozen byte tables of the core encoder (src/core/terminal/tests/golden):
// every key and every mouse case of the S0 tables, in the modes the line
// names. The core encoder must produce exactly these bytes for a program
// that asked for those modes.

import "core:reflect"
import "core:strings"
import "core:testing"
import ie "../../../src/core/terminal/input_encode"
import parser "../../../src/core/terminal/parser"
import ss ".."
import terminal "../../../src/core/terminal"
import core "../../../src/features/session_core"

KEY_GOLDEN :: #load("../../../src/core/terminal/tests/golden/input_encode_key.txt", string)

MOUSE_GOLDEN :: #load("../../../src/core/terminal/tests/golden/input_encode_mouse.txt", string)

// Key_Case: one line of the key golden table.
Key_Case :: struct {
	key:        ie.Key,
	char:       rune,
	has_char:   bool,
	mods:       ie.Mods,
	flags:      u8,
	app_cursor: bool,
	kind:       ie.Key_Event_Kind,
	hex:        string,
}

// Mouse_Case: one line of the mouse golden table.
Mouse_Case :: struct {
	mode:     parser.Mouse_Tracking_Mode,
	format:   parser.Mouse_Format,
	kind:     ie.Mouse_Kind,
	button:   ie.Mouse_Button,
	mods:     ie.Mods,
	col, row: int,
	px, py:   int,
	hex:      string,
}

// check_key_golden: every line of the key table is what the core encoder
// produces for the modes the line names (kitty flags f, DECCKM a).
check_key_golden :: proc(t: ^testing.T) -> bool {
	lines := strings.split_lines(KEY_GOLDEN, context.temp_allocator)
	return check_key_lines(t, lines)
}

// check_mouse_golden: every line of the mouse table is what the core encoder
// produces for the modes the line names (tracking mode and format).
check_mouse_golden :: proc(t: ^testing.T) -> bool {
	lines := strings.split_lines(MOUSE_GOLDEN, context.temp_allocator)
	return check_mouse_lines(t, lines)
}

@(private = "file")
check_key_lines :: proc(t: ^testing.T, lines: []string) -> bool {
	term: terminal.Terminal
	inited := false
	flags: u8
	app: bool
	out: [dynamic]u8
	defer delete(out)
	ok := true
	for line in lines {
		if !ok do break
		if line == "" do continue
		c, parsed := parse_key_case(line)
		if !testing.expectf(t, parsed, "golden key line not understood: %s", line) {
			ok = false
			break
		}
		if !inited || c.flags != flags || c.app_cursor != app {
			if inited do terminal.terminal_destroy(&term)
			terminal.terminal_init(&term, 4, 20)
			inited = true
			if !feed_key_modes(t, &term, c.flags, c.app_cursor) {
				ok = false
				break
			}
			flags, app = c.flags, c.app_cursor
		}
		ok = expect_key_bytes(t, &term, &out, c)
	}
	if inited do terminal.terminal_destroy(&term)
	return ok
}

@(private = "file")
check_mouse_lines :: proc(t: ^testing.T, lines: []string) -> bool {
	term: terminal.Terminal
	inited := false
	tracking: u16
	format: u16
	out: [dynamic]u8
	defer delete(out)
	ok := true
	for line in lines {
		if !ok do break
		if line == "" do continue
		c, parsed := parse_mouse_case(line)
		if !testing.expectf(t, parsed, "golden mouse line not understood: %s", line) {
			ok = false
			break
		}
		if !inited || mouse_tracking_of(c.mode) != tracking || mouse_format_of(c.format) != format {
			if inited do terminal.terminal_destroy(&term)
			terminal.terminal_init(&term, 4, 20)
			inited = true
			if !feed_mouse_modes(t, &term, mouse_tracking_of(c.mode), mouse_format_of(c.format)) {
				ok = false
				break
			}
			tracking, format = mouse_tracking_of(c.mode), mouse_format_of(c.format)
		}
		ok = expect_mouse_bytes(t, &term, &out, c)
	}
	if inited do terminal.terminal_destroy(&term)
	return ok
}

// expect_key_bytes: the core encoder writes the golden bytes for this case.
@(private = "file")
expect_key_bytes :: proc(t: ^testing.T, term: ^terminal.Terminal, out: ^[dynamic]u8, c: Key_Case) -> bool {
	ev := ie.Key_Event{key = c.key, char = c.char, mods = c.mods, kind = c.kind}
	res, ok := ie.encode_key(ev, ie.Key_Modes{app_cursor = c.app_cursor, kitty_flags = c.flags})
	if !testing.expect(t, ok, "the golden line has no byte form") do return false
	if !testing.expect_value(t, hex_of(res.bytes[:res.len]), c.hex) do return false
	inp: ss.Input = ev
	clear(out)
	err := core.core_encode_input(&term.parser, inp, out)
	if !testing.expect_value(t, err, ss.Error.None) do return false
	return testing.expect_value(t, hex_of(out[:]), c.hex)
}

// expect_mouse_bytes: the core encoder writes the golden bytes for this case.
@(private = "file")
expect_mouse_bytes :: proc(t: ^testing.T, term: ^terminal.Terminal, out: ^[dynamic]u8, c: Mouse_Case) -> bool {
	ev := ie.Mouse_Event{kind = c.kind, button = c.button, mods = c.mods, col = c.col, row = c.row, px = c.px, py = c.py}
	res, ok := ie.encode_mouse(ev, ie.Mouse_Modes{mode = c.mode, format = c.format})
	if !testing.expect(t, ok, "the golden line has no byte form") do return false
	if !testing.expect_value(t, hex_of(res.bytes[:res.len]), c.hex) do return false
	inp: ss.Input = ev
	clear(out)
	err := core.core_encode_input(&term.parser, inp, out)
	if !testing.expect_value(t, err, ss.Error.None) do return false
	return testing.expect_value(t, hex_of(out[:]), c.hex)
}

// parse_key_case reads "k=Enter c=- m=- f=0 a=0 t=P -> 0d".
@(private = "file")
parse_key_case :: proc(line: string) -> (c: Key_Case, ok: bool) {
	arrow := strings.index(line, " -> ")
	if arrow < 0 do return
	c.hex = strings.trim_space(line[arrow+4:])
	head := line[:arrow]
	if len(head) < 3 do return
	name := head[2:]
	if sp := strings.index(name, " "); sp >= 0 do name = name[:sp]
	key, found := reflect.enum_from_name(ie.Key, name)
	if !found do return
	c.key = key
	c.app_cursor = field_of(head, " a=") == "1"
	c.flags = u8(int_of(field_of(head, " f=")))
	c.mods = mods_of(field_of(head, " m="))
	kind: ie.Key_Event_Kind
	kind, found = key_kind_by_name(field_of(head, " t="))
	if !found do return
	c.kind = kind
	ci := strings.index(head, " c=")
	if ci >= 0 && ci+3 < len(head) {
		ch := head[ci+3]
		if ch != '-' { c.char = rune(ch); c.has_char = true }
	}
	return c, true
}

// parse_mouse_case reads "mode=X10 fmt=X10 k=Press b=Left m=- at=1,1 -> ...".
@(private = "file")
parse_mouse_case :: proc(line: string) -> (c: Mouse_Case, ok: bool) {
	arrow := strings.index(line, " -> ")
	if arrow < 0 do return
	c.hex = strings.trim_space(line[arrow+4:])
	head := line[:arrow]
	mode, found := reflect.enum_from_name(parser.Mouse_Tracking_Mode, field_of(head, "mode="))
	if !found do return
	c.mode = mode
	format: parser.Mouse_Format
	format, found = reflect.enum_from_name(parser.Mouse_Format, field_of(head, " fmt="))
	if !found do return
	c.format = format
	kind: ie.Mouse_Kind
	kind, found = reflect.enum_from_name(ie.Mouse_Kind, field_of(head, " k="))
	if !found do return
	c.kind = kind
	button: ie.Mouse_Button
	button, found = reflect.enum_from_name(ie.Mouse_Button, field_of(head, " b="))
	if !found do return
	c.button = button
	c.mods = mods_of(field_of(head, " m="))
	c.col, c.row = pair_of(field_of(head, " at="))
	c.px, c.py = pair_of(field_of(head, " px="))
	return c, true
}
