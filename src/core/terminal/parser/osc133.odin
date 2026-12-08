package terminal_parser

// OSC 133 semantic prompts, read the one way the parser, the session and the
// core all share.
//   [SP] https://gitlab.freedesktop.org/Per_Bothner/specifications/blob/master/proposals/semantic-prompts.md
//   [KI] kitty's options: https://sw.kovidgoyal.net/kitty/shell-integration/
// OSC 633 A-D (VS Code) have the same form and are read through here too.

import decimal "../../decimal"
import "core:strings"

Prompt_Kind :: enum u8 {
	Initial,      // k=i, the default
	Continuation, // k=c: the user may go back and edit earlier lines
	Secondary,    // k=s: PS2 ([KI] "the secondary (PS2) prompt is starting at the current line")
	Right,        // k=r
}

Osc133 :: struct {
	cmd:      u8, // 'A' 'B' 'C' 'D' 'I' 'L' 'N' 'P'; 0 when the payload names no command
	kind:     Prompt_Kind, // k= of A, N and P
	redraw:   bool,        // A/N without [KI] redraw=0
	click:    u8,          // A/N [KI] click_events: 0 none, 1 absolute y, 2 y relative to the prompt
	has_code: bool,        // D: an exit code, err= taking precedence
	code:     i32,
	options:  string,      // the text after "<cmd>;" (C's cmdline is read from it)
}

// osc133_parse reads "<cmd>[;option]...". The command is one letter ([SP]
// "OSC \"133;C\""); anything else names none. Options an A, N, P or D does not
// know are ignored ([SP] "A terminal must ignore an option whose option-name
// it doesn't recognize").
osc133_parse :: proc(payload: string) -> (m: Osc133) {
	m.redraw = true
	if len(payload) == 0 || (len(payload) > 1 && payload[1] != ';') do return
	switch payload[0] {
	case 'A', 'B', 'C', 'D', 'I', 'L', 'N', 'P':
	case:
		return
	}
	m.cmd = payload[0]
	if len(payload) > 2 do m.options = payload[2:]
	switch m.cmd {
	case 'A', 'N', 'P':
		rest := m.options
		for opt in strings.split_iterator(&rest, ";") {
			switch opt {
			case "k=i": m.kind = .Initial
			case "k=c": m.kind = .Continuation
			case "k=s": m.kind = .Secondary
			case "k=r": m.kind = .Right
			case "redraw=0": m.redraw = false
			case "click_events=1": m.click = 1
			case "click_events=2": m.click = 2
			}
		}
	case 'D':
		_osc133_exit(&m)
	}
	return
}

// _osc133_exit: [SP] "OSC \"133;D\" [\";\" exit-code options]": the exit code
// is a decimal i32 (one that does not fit is none). "there may be an err=
// option, which non-legacy terminals should give precedence to ... an empty
// string is success, and any non-empty value (which need not be an integer)
// is an error code": an empty err= reads as 0, an integer one as that code; a
// non-integer one cannot be carried as a code, so the exit code stands.
@(private = "file")
_osc133_exit :: proc(m: ^Osc133) {
	rest := m.options
	first := true
	for opt in strings.split_iterator(&rest, ";") {
		if first && strings.index_byte(opt, '=') < 0 {
			m.has_code, m.code = _osc133_i32(opt)
		}
		first = false
		if strings.has_prefix(opt, "err=") {
			v := opt[len("err="):]
			if len(v) == 0 {
				m.has_code, m.code = true, 0
			} else if ok, code := _osc133_i32(v); ok {
				m.has_code, m.code = true, code
			}
		}
	}
}

@(private = "file")
_osc133_i32 :: proc(s: string) -> (bool, i32) {
	v, ok := decimal.parse_i64(s)
	if !ok || v < i64(min(i32)) || v > i64(max(i32)) do return false, 0
	return true, i32(v)
}

// osc633_as_133: VS Code's A (prompt start), B (prompt end), C (pre-execution)
// and D [; exitcode] (finished) are 133's A, B, C and D. 633's P is a property
// and E a command line, never 133's.
osc633_as_133 :: proc(payload: string) -> (Osc133, bool) {
	if len(payload) == 0 do return {}, false
	switch payload[0] {
	case 'A', 'B', 'C', 'D':
		m := osc133_parse(payload)
		return m, m.cmd != 0
	}
	return {}, false
}
