package feature_session_core

// Raw input sanitizing (D7, SS26): bytes an agent or a VT adapter typed reach
// the program only as what a person could type for the program's modes now.
// Reports the program did not ask for (mouse, focus) and anything a host
// terminal answers with (DA, DSR/CPR, DECRPM, window reports, OSC/DCS/APC
// strings) are dropped; text outside escape sequences must be UTF-8.

import "core:unicode/utf8"
import ss "../../../packages/state_sync"
import parser "../../../packages/vt/parser"

// core_raw_filter appends what of raw may reach the program reading the grid
// of parser p to out;
// .Bad_Input (out unchanged) for invalid UTF-8 text or an oversized input.
core_raw_filter :: proc(p: ^parser.Parser, raw: []u8, out: ^[dynamic]u8) -> ss.Error {
	if len(raw) > ss.INPUT_MAX_BYTES do return .Bad_Input
	start := len(out)
	for i := 0; i < len(raw); {
		if raw[i] != 0x1b {
			n := _text_run(raw[i:])
			if !utf8.valid_string(string(raw[i:][:n])) {
				resize(out, start)
				return .Bad_Input
			}
			append(out, ..raw[i:][:n])
			i += n
			continue
		}
		n, keep := _escape(p, raw[i:])
		if keep do append(out, ..raw[i:][:n])
		i += n
	}
	return .None
}

// _text_run: bytes up to the next ESC.
@(private = "file")
_text_run :: proc(b: []u8) -> int {
	for c, i in b do if c == 0x1b do return i
	return len(b)
}

// _escape measures the sequence at b[0] = ESC and says whether it may pass.
@(private = "file")
_escape :: proc(p: ^parser.Parser, b: []u8) -> (n: int, keep: bool) {
	if len(b) < 2 do return len(b), true // a lone ESC: the Escape key
	switch b[1] {
	case '[':
		return _csi(p, b)
	case ']', 'P', '_', '^', 'X':
		return _string_end(b), false // OSC, DCS, APC, PM, SOS: never typed
	case 'O':
		return min(3, len(b)), true // SS3 keys
	}
	return 2, true // Alt + a key
}

// _string_end: past the BEL or ST ending a string sequence, or the end.
@(private = "file")
_string_end :: proc(b: []u8) -> int {
	for i := 2; i < len(b); i += 1 {
		if b[i] == 0x07 do return i + 1
		if b[i] == 0x1b && i + 1 < len(b) && b[i + 1] == '\\' do return i + 2
	}
	return len(b)
}

// _csi classifies a CSI sequence by its marker, parameters and final byte.
@(private = "file")
_csi :: proc(p: ^parser.Parser, b: []u8) -> (n: int, keep: bool) {
	i := 2
	marker: u8
	if i < len(b) && b[i] >= '<' && b[i] <= '?' {
		marker = b[i]
		i += 1
	}
	params_at := i
	for i < len(b) && b[i] >= 0x30 && b[i] <= 0x3f do i += 1
	params := b[params_at:i]
	inter := i
	for i < len(b) && b[i] >= 0x20 && b[i] <= 0x2f do i += 1
	if i >= len(b) do return len(b), true // cut short: let it through as typed
	final := b[i]
	n = i + 1
	mouse := p.mouse_mode != .None
	switch {
	case marker == '<':
		return n, mouse && (final == 'M' || final == 'm') // SGR mouse
	case marker != 0:
		return n, false // ? > = replies (DA2/3, DECRPM, kitty flags, private DSR)
	case final == 'M' && len(params) == 0:
		return min(n + 3, len(b)), mouse // X10 mouse: three raw bytes follow
	case final == 'M':
		return n, mouse // urxvt mouse
	case (final == 'I' || final == 'O') && len(params) == 0:
		return n, p.report_focus
	case final == 'c', final == 'n', final == 't':
		return n, false // DA1, DSR status, window reports: answers, not keys
	case final == 'y' && inter < i && b[inter] == '$':
		return n, false // DECRPM
	case final == 'R':
		return n, _modified_key(params) // CPR unless it is a modified F3 (CSI 1;m R)
	}
	return n, true
}

// _modified_key: params of the form "1;<mods>", which a key with modifiers
// sends; a cursor position report has a row and a column instead.
@(private = "file")
_modified_key :: proc(params: []u8) -> bool {
	return len(params) >= 3 && params[0] == '1' && params[1] == ';'
}
