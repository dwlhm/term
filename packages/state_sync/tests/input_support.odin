package state_sync_tests

// Shared helpers for the State Sync v1 input contract tests (SS9-SS12, SS39,
// SS41): the modes a program asks of its terminal, the bytes the core
// encoder produces, and the fields of the frozen golden tables.

import "core:fmt"
import "core:strings"
import "core:testing"
import ie "../../../src/core/terminal/input_encode"
import parser "../../../src/core/terminal/parser"
import terminal "../../../src/core/terminal"

// HEX_DIGITS: the golden tables write bytes in lower case hex.
@(private = "file")
HEX_DIGITS := "0123456789abcdef"

// hex_of renders bytes the way the golden tables write them.
hex_of :: proc(data: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for x in data {
		strings.write_byte(&b, HEX_DIGITS[x >> 4])
		strings.write_byte(&b, HEX_DIGITS[x & 0xf])
	}
	return strings.to_string(b)
}

// count_of counts the occurrences of needle in hay.
count_of :: proc(hay, needle: string) -> int {
	n := 0
	for i in 0 ..< len(hay) - len(needle) + 1 do if hay[i:i+len(needle)] == needle do n += 1
	return n
}

// field_of reads the value of a " key=" field up to the next space.
field_of :: proc(head, key: string) -> string {
	i := strings.index(head, key)
	if i < 0 do return ""
	rest := head[i+len(key):]
	j := strings.index(rest, " ")
	if j < 0 do return rest
	return rest[:j]
}

// int_of reads a decimal number.
int_of :: proc(s: string) -> int {
	n := 0
	for ch in s do if ch >= '0' && ch <= '9' do n = n*10 + int(ch-'0')
	return n
}

// pair_of reads a "n,n" field.
pair_of :: proc(s: string) -> (int, int) {
	i := strings.index(s, ",")
	if i < 0 do return 0, 0
	return int_of(s[:i]), int_of(s[i+1:])
}

// mods_of reads the golden mods field ("-", "S", "AC", ...).
mods_of :: proc(s: string) -> ie.Mods {
	m: ie.Mods
	for ch in s {
		switch ch {
		case 'S': m |= ie.Mods{.Shift}
		case 'A': m |= ie.Mods{.Alt}
		case 'C': m |= ie.Mods{.Ctrl}
		case 'U': m |= ie.Mods{.Super}
		}
	}
	return m
}

// key_kind_by_name reads the golden kind letter ("P", "R", "X").
key_kind_by_name :: proc(name: string) -> (ie.Key_Event_Kind, bool) {
	switch name {
	case "P": return .Press, true
	case "R": return .Repeat, true
	case "X": return .Release, true
	}
	return .Press, false
}

// mouse_tracking_of: the mode number a program asks for (?9, ?1000, ...).
mouse_tracking_of :: proc(mode: parser.Mouse_Tracking_Mode) -> u16 {
	#partial switch mode {
	case .X10: return 9
	case .Normal: return 1000
	case .Button_Event: return 1002
	case .Any_Event: return 1003
	}
	return 0
}

// mouse_format_of: the format number a program asks for (0 = legacy X10).
mouse_format_of :: proc(format: parser.Mouse_Format) -> u16 {
	#partial switch format {
	case .Sgr: return 1006
	case .Sgr_Pixel: return 1016
	case .Utf8: return 1005
	case .Urxvt: return 1015
	}
	return 0
}

// mouse_modes_for: the encoder modes of a tracking and a format number.
mouse_modes_for :: proc(tracking: u16, format: u16) -> ie.Mouse_Modes {
	modes: ie.Mouse_Modes
	modes.mode = .Normal
	switch tracking {
	case 9:    modes.mode = .X10
	case 1002: modes.mode = .Button_Event
	case 1003: modes.mode = .Any_Event
	}
	modes.format = .X10
	switch format {
	case 1006: modes.format = .Sgr
	case 1016: modes.format = .Sgr_Pixel
	case 1005: modes.format = .Utf8
	case 1015: modes.format = .Urxvt
	}
	return modes
}

// feed_key_modes puts the terminal into the key modes a program asks for:
// DECCKM (?1) and the kitty keyboard flags (CSI > flags u).
feed_key_modes :: proc(t: ^testing.T, term: ^terminal.Terminal, flags: u8, app: bool) -> bool {
	if app do terminal.terminal_feed_string(term, "\x1b[?1h")
	if flags != 0 do terminal.terminal_feed_string(term, fmt.tprintf("\x1b[>%du", flags))
	if !testing.expect_value(t, terminal.terminal_kitty_keyboard_flags(term), flags) do return false
	if !testing.expect_value(t, terminal.terminal_cursor_key_mode(term), app) do return false
	return true
}

// feed_mouse_modes puts the terminal into a mouse tracking mode (?9, ?1000,
// ?1002, ?1003) and a mouse format (?1006, ?1016).
feed_mouse_modes :: proc(t: ^testing.T, term: ^terminal.Terminal, tracking: u16, format: u16) -> bool {
	terminal.terminal_feed_string(term, fmt.tprintf("\x1b[?%dh", tracking))
	if format != 0 do terminal.terminal_feed_string(term, fmt.tprintf("\x1b[?%dh", format))
	want := mouse_modes_for(tracking, format)
	if !testing.expect_value(t, term.parser.mouse_mode, want.mode) do return false
	if !testing.expect_value(t, term.parser.mouse_format, want.format) do return false
	return true
}

// feed_focus_mode asks for focus reports (?1004).
feed_focus_mode :: proc(t: ^testing.T, term: ^terminal.Terminal) -> bool {
	terminal.terminal_feed_string(term, "\x1b[?1004h")
	return testing.expect_value(t, term.parser.report_focus, true)
}

// feed_paste_mode asks for bracketed paste (?2004).
feed_paste_mode :: proc(t: ^testing.T, term: ^terminal.Terminal) -> bool {
	terminal.terminal_feed_string(term, "\x1b[?2004h")
	return testing.expect_value(t, term.parser.bracketed_paste, true)
}
