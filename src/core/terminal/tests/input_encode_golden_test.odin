package terminal_tests

// Byte-for-byte freeze of the key and mouse encodings: every mode the terminal
// can answer with, so a refactor can prove it still produces identical bytes.
// TERM_GOLDEN_UPDATE=1 rewrites the golden files from the repo root.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import ie "../input_encode"
import parser "../parser"

@(private = "file")
KEY_GOLDEN :: #load("golden/input_encode_key.txt", string)

@(private = "file")
MOUSE_GOLDEN :: #load("golden/input_encode_mouse.txt", string)

@(private = "file")
KEY_PATH :: "src/core/terminal/tests/golden/input_encode_key.txt"

@(private = "file")
MOUSE_PATH :: "src/core/terminal/tests/golden/input_encode_mouse.txt"

@(private = "file")
CHARS :: [?]rune{'a', 'z', '0', '9', ' ', '[', '/', '`'}

@(private = "file")
MODS :: [?]ie.Mods{{}, {.Shift}, {.Alt}, {.Ctrl}, {.Super}, {.Shift, .Ctrl}, {.Alt, .Ctrl}, {.Shift, .Alt, .Ctrl}, {.Shift, .Alt, .Ctrl, .Super}}

// {app_cursor, kitty_flags, modify_other_keys, keypad_app, kitty_super_keys}: legacy, DECCKM, then the flag sets programs push (default kitty_super_keys=false).
@(private = "file")
MODES :: [?]ie.Key_Modes{{false, 0, 0, false, false}, {true, 0, 0, false, false}, {false, 1, 0, false, false}, {true, 1, 0, false, false}, {false, 3, 0, false, false}, {false, 8, 0, false, false}, {false, 11, 0, false, false}, {false, 31, 0, false, false}}

@(private = "file")
MOUSE_MODS :: [?]ie.Mods{{}, {.Shift}, {.Alt}, {.Ctrl}, {.Shift, .Alt, .Ctrl}}

@(private = "file")
_Position :: struct {
	col, row, px, py: int,
}

// Legacy X10 tops out at cell 223 (32 + 223 = 255); 300,40 tells column from row.
@(private = "file")
POSITIONS :: [?]_Position{{1, 1, 1, 1}, {223, 223, 1780, 3560}, {224, 224, 1790, 3580}, {300, 40, 2400, 640}}

@(private = "file")
_mods_text :: proc(mods: ie.Mods) -> string {
	if mods == {} do return "-"
	b := strings.builder_make(context.temp_allocator)
	if .Shift in mods do strings.write_byte(&b, 'S')
	if .Alt in mods do strings.write_byte(&b, 'A')
	if .Ctrl in mods do strings.write_byte(&b, 'C')
	if .Super in mods do strings.write_byte(&b, 'U')
	return strings.to_string(b)
}

@(private = "file")
_char_text :: proc(ev: ie.Key_Event) -> string {
	if ev.key != .Char do return "-"
	return fmt.tprintf("%c", ev.char)
}

@(private = "file")
_kind_letter :: proc(kind: ie.Key_Event_Kind) -> byte {
	switch kind {
	case .Press:   return 'P'
	case .Repeat:  return 'R'
	case .Release: return 'X'
	}
	return 'P'
}

@(private = "file")
_hex :: proc(b: ^strings.Builder, data: []u8) {
	digits := "0123456789abcdef"
	for x in data {
		strings.write_byte(b, digits[x >> 4])
		strings.write_byte(b, digits[x & 0xf])
	}
}

@(private = "file")
_key_case :: proc(b: ^strings.Builder, ev: ie.Key_Event, modes: ie.Key_Modes) {
	for kind in ie.Key_Event_Kind {
		// Legacy bytes have no event field: only report what the program asked for.
		if kind != .Press && (modes.kitty_flags & ie.KITTY_KBD_EVENT_TYPES) == 0 do continue
		e := ev
		e.kind = kind
		res, ok := ie.encode_key(e, modes)
		if !ok do continue
		fmt.sbprintf(
			b,
			"k=%v c=%s m=%s f=%d a=%d t=%c -> ",
			e.key,
			_char_text(e),
			_mods_text(e.mods),
			modes.kitty_flags,
			1 if modes.app_cursor else 0,
			_kind_letter(kind),
		)
		_hex(b, res.bytes[:res.len])
		strings.write_byte(b, '\n')
	}
}

@(private = "file")
_key_table :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	for key in ie.Key {
		if key == .None || key == .Char do continue // .None has no bytes; .Char has its own matrix
		for mods in MODS {
			for modes in MODES do _key_case(&b, {key = key, mods = mods}, modes)
		}
	}
	for char in CHARS {
		for mods in MODS {
			for modes in MODES do _key_case(&b, {key = .Char, char = char, mods = mods}, modes)
		}
	}
	return strings.to_string(b)
}

@(private = "file")
_mouse_case :: proc(b: ^strings.Builder, ev: ie.Mouse_Event, modes: ie.Mouse_Modes) {
	res, ok := ie.encode_mouse(ev, modes)
	if !ok do return
	fmt.sbprintf(b, "mode=%v fmt=%v k=%v b=%v m=%s at=%d,%d", modes.mode, modes.format, ev.kind, ev.button, _mods_text(ev.mods), ev.col, ev.row)
	// Only SGR-pixel reports pixels; the other formats ignore px/py.
	if modes.format == .Sgr_Pixel do fmt.sbprintf(b, " px=%d,%d", ev.px, ev.py)
	strings.write_string(b, " -> ")
	_hex(b, res.bytes[:res.len])
	strings.write_byte(b, '\n')
}

@(private = "file")
_mouse_events :: proc(b: ^strings.Builder, modes: ie.Mouse_Modes) {
	for kind in ie.Mouse_Kind {
		for button in ie.Mouse_Button {
			for mods in MOUSE_MODS {
				for p in POSITIONS {
					ev := ie.Mouse_Event{kind = kind, button = button, mods = mods, col = p.col, row = p.row, px = p.px, py = p.py}
					_mouse_case(b, ev, modes)
				}
			}
		}
	}
}

@(private = "file")
_mouse_table :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	for mode in parser.Mouse_Tracking_Mode {
		for format in parser.Mouse_Format do _mouse_events(&b, {mode, format})
	}
	return strings.to_string(b)
}

@(private = "file")
_golden_update :: proc() -> bool {
	return os.get_env("TERM_GOLDEN_UPDATE", context.temp_allocator) == "1"
}

// _expect_golden reports the first differing line, not thousands of bytes.
@(private = "file")
_expect_golden :: proc(t: ^testing.T, label, path, got, want: string) {
	g := strings.split_lines(got, context.temp_allocator)
	w := strings.split_lines(want, context.temp_allocator)
	for i in 0 ..< max(len(g), len(w)) {
		gl := g[i] if i < len(g) else "<eof>"
		wl := w[i] if i < len(w) else "<eof>"
		if gl == wl do continue
		testing.expectf(t, false, "%s: %s line %d differs (TERM_GOLDEN_UPDATE=1 regenerates)\n  want: %s\n  got:  %s", label, path, i + 1, wl, gl)
		return
	}
}

@(test)
test_input_encode_key_golden :: proc(t: ^testing.T) {
	got := _key_table()
	if _golden_update() {
		err := os.write_entire_file(KEY_PATH, got)
		testing.expectf(t, err == nil, "%s: write: %v", KEY_PATH, err)
		return
	}
	_expect_golden(t, "key", KEY_PATH, got, KEY_GOLDEN)
}

@(test)
test_input_encode_mouse_golden :: proc(t: ^testing.T) {
	got := _mouse_table()
	if _golden_update() {
		err := os.write_entire_file(MOUSE_PATH, got)
		testing.expectf(t, err == nil, "%s: write: %v", MOUSE_PATH, err)
		return
	}
	_expect_golden(t, "mouse", MOUSE_PATH, got, MOUSE_GOLDEN)
}
