package headless

// Raw input sanitizing (D7, SS26): bytes an agent or a VT adapter typed reach
// the program only as what a person could type for the program's modes now.
// Reports the program did not ask for (mouse, focus) and anything a host
// terminal answers with (DA, DSR/CPR, DECRPM, window reports, OSC/DCS/APC
// strings) are dropped; text outside escape sequences must be UTF-8.

import "core:unicode/utf8"
import ss "../state_sync"
import parser "../vt/parser"

// raw_filter appends what of raw may reach the program reading the grid
// of parser p to out. Each call stands alone: an ESC that ends one input and
// text that starts the next pass, since that is also Esc then a typed key.
// .Bad_Input (out unchanged) for invalid UTF-8 text or an oversized input.
raw_filter :: proc(p: ^parser.Parser, raw: []u8, out: ^[dynamic]u8) -> ss.Error {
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
		i += _escape(p, raw[i:], out)
	}
	return .None
}

// _text_run: bytes up to the next ESC.
@(private = "file")
_text_run :: proc(b: []u8) -> int {
	for c, i in b do if c == 0x1b do return i
	return len(b)
}

// The filter reads raw input the way the program's parser will (Paul Flo
// Williams, "A parser for DEC's ANSI-compatible video terminals",
// https://vt100.net/emu/dec_ansi_parser, modified 2017-08-25): ESC is an
// "anywhere" transition that cancels a sequence in progress; inside escape and
// CSI states "event 00-17,19,1C-1F / execute" and "event 7F / ignore" keep the
// state; CAN and SUB ("18,1A / execute") cancel to ground. So a reply cannot
// hide behind a leading ESC, an Alt+Ctrl key, or a control inside a CSI.
@(private = "file") _ESC :: 0x1b
@(private = "file") _CAN :: 0x18
@(private = "file") _SUB :: 0x1a

// _in_sequence: a byte the parser runs or ignores without leaving the
// sequence it is reading.
@(private = "file")
_in_sequence :: proc(c: u8) -> bool {
	return (c < 0x20 && c != _ESC && c != _CAN && c != _SUB) || c == 0x7f
}

// _escape appends what of the sequence at b[0] = ESC may pass to out; how
// many bytes of b it read.
@(private = "file")
_escape :: proc(p: ^parser.Parser, b: []u8, out: ^[dynamic]u8) -> int {
	mark := len(out)
	append(out, b[0])
	i := 1
	for i < len(b) && _in_sequence(b[i]) {
		append(out, b[i]) // Alt+Ctrl+key, Alt+Backspace
		i += 1
	}
	if i == len(b) do return i // a lone ESC (the Escape key) or one of those keys
	if b[i] >= 0x80 do return i // Alt + a character: the text after ESC is checked as UTF-8
	switch b[i] {
	case _ESC, _CAN, _SUB:
		return i // a new sequence starts there, or the program drops this one
	case '[':
		n, keep := _csi(p, b[i:], out)
		if !keep do resize(out, mark)
		return i + n
	case ']', 'P', '_', '^', 'X':
		resize(out, mark)
		return _string_end(b, i + 1) // OSC, DCS, APC, PM, SOS: never typed
	case 'O':
		// ESC O dispatches; the byte after it is read in ground state, so it
		// belongs to the key only when it is a plain character (SS3 keys).
		append(out, b[i])
		if i + 1 < len(b) && b[i + 1] >= 0x20 && b[i + 1] <= 0x7e {
			append(out, b[i + 1])
			return i + 2
		}
		return i + 1
	}
	append(out, b[i])
	return i + 1 // Alt + a key
}

// _string_end: past the BEL or ST ending a string sequence that starts
// before from, or the end.
@(private = "file")
_string_end :: proc(b: []u8, from: int) -> int {
	for i := from; i < len(b); i += 1 {
		if b[i] == 0x07 do return i + 1
		if b[i] == _ESC && i + 1 < len(b) && b[i + 1] == '\\' do return i + 2
	}
	return len(b)
}

// _csi appends the CSI sequence at b[0] = '[' to out (the caller wrote its
// ESC) and classifies it by its marker, parameters and final byte. Controls
// inside it are left out: the parser runs them, no key sends them.
@(private = "file")
_csi :: proc(p: ^parser.Parser, b: []u8, out: ^[dynamic]u8) -> (n: int, keep: bool) {
	start := len(out)
	append(out, b[0])
	i := 1
	final: u8
	for ; i < len(b); i += 1 {
		c := b[i]
		if c == _ESC || c == _CAN || c == _SUB do return i, true // cut by the program: let it through as typed
		if c >= 0x80 do return i, true // cut by text, which is checked as UTF-8
		if _in_sequence(c) do continue
		append(out, c)
		if c >= 0x40 {
			final = c
			i += 1
			break
		}
	}
	if final == 0 do return i, true // cut short: let it through as typed
	n = i
	seq := out[start + 1:len(out) - 1] // marker, parameters, intermediates
	j := 0
	marker: u8
	if j < len(seq) && seq[j] >= '<' && seq[j] <= '?' {
		marker = seq[j]
		j += 1
	}
	params_at := j
	for j < len(seq) && seq[j] >= 0x30 && seq[j] <= 0x3f do j += 1
	params := seq[params_at:j]
	dollar := j < len(seq) && seq[j] == '$'
	mouse := p.mouse_mode != .None
	switch {
	case marker == '<':
		return n, mouse && (final == 'M' || final == 'm') // SGR mouse
	case marker != 0:
		return n, false // ? > = replies (DA2/3, DECRPM, kitty flags, private DSR)
	case final == 'M' && len(params) == 0:
		// X10 mouse: three bytes, each 32 + a value. A control among them
		// means no report: what follows is read afresh. A report passes
		// only when the program asked for mouse reports and it is whole. A high
		// byte is a coordinate past 95, which that program reads as one.
		raw := b[n:min(n + 3, len(b))]
		for c in raw do if c < 0x20 do return n, false
		keep = mouse && len(raw) == 3
		if keep do append(out, ..raw)
		return n + len(raw), keep
	case final == 'M':
		return n, mouse // urxvt mouse
	case (final == 'I' || final == 'O') && len(params) == 0:
		return n, p.report_focus
	case final == 'c', final == 'n', final == 't':
		return n, false // DA1, DSR status, window reports: answers, not keys
	case final == 'y' && dollar:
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
