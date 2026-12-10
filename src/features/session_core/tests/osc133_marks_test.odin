package feature_session_core_tests

// The state machine's view of every semantic-prompt mark, and kitty's
// click_events through the one input encoder.

import "core:testing"
import core ".."
import ss "../../../../packages/state_sync"
import terminal "../../../../packages/vt"
import ie "../../../../packages/vt/input_encode"

@(test)
test_osc133_marks_map_onto_the_state_machine :: proc(t: ^testing.T) {
	Want :: struct { payload: string, mark: core.Osc133_Mark, has: bool, code: i32 }
	for w in ([]Want{
		{"A", .A, false, 0},
		{"A;click_events=1", .A, false, 0},
		{"N;aid=3", .A, false, 0},
		{"A;k=s", .P, false, 0}, // a PS2 starts no new prompt
		{"P;k=c", .P, false, 0},
		{"I", .B, false, 0},
		{"L", .None, false, 0},
		{"AX", .None, false, 0},
		{"C;cmdline_url=ls", .C, false, 0},
		{"D;0;err=3", .D, true, 3},
		{"D;1;err=", .D, true, 0},
		{"D;2;err=CANCEL", .D, true, 2},
		{"D;err=4", .D, true, 4},
	}) {
		mark, has, code := core.parse_osc133_payload(w.payload)
		testing.expectf(t, mark == w.mark && has == w.has && code == w.code, "%q: got %v %v %d", w.payload, mark, has, code)
	}
}

@(test)
test_prompt_click_goes_through_the_input_encoder :: proc(t: ^testing.T) {
	term: terminal.Terminal
	terminal.terminal_init(&term, 24, 80)
	defer terminal.terminal_destroy(&term)
	out := make([dynamic]u8, context.temp_allocator)
	press := ie.Mouse_Event{kind = .Press, button = .Left, col = 4, row = 1}

	testing.expect_value(t, core.core_encode_input(&term.parser, press, &out), ss.Error.Unsupported)
	terminal.terminal_feed_string(&term, "\x1b]133;A;click_events=1\x07$ \x1b]133;B\x07")
	testing.expect_value(t, core.core_encode_input(&term.parser, press, &out), ss.Error.None)
	testing.expect_value(t, string(out[:]), "\x1b[<0;4;1M")
	// the release is not sent ([KI] mouse.c sends a PRESS only)
	clear(&out)
	release := press
	release.kind = .Release
	testing.expect_value(t, core.core_encode_input(&term.parser, release, &out), ss.Error.Unsupported)
	// a program that tracks the mouse gets its own report, in its format
	terminal.terminal_feed_string(&term, "\x1b[?1000h")
	testing.expect_value(t, core.core_encode_input(&term.parser, press, &out), ss.Error.None)
	testing.expect_value(t, string(out[:]), "\x1b[M $!")
}
