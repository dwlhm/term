package state_sync_tests

// SS26: sanitizing at the core (D7). Raw input keeps only what a person could
// type for the program's modes; pastes cannot leave bracketed paste; oversized
// or broken input is refused; nothing a client gets to show carries controls.

import "core:strings"
import "core:testing"
import ss ".."
import terminal "../../../src/core/terminal"
import core "../../../src/features/session_core"

@(private = "file")
_raw :: proc(term: ^terminal.Terminal, bytes: string) -> (string, ss.Error) {
	out := make([dynamic]u8, context.temp_allocator)
	inp: ss.Input = ss.Raw_Input{bytes = transmute([]u8)bytes}
	err := core.core_encode_input(&term.parser, inp, &out)
	return string(out[:]), err
}

@(test)
test_ss26_raw_input_keeps_only_typing :: proc(t: ^testing.T) {
	term: terminal.Terminal
	terminal.terminal_init(&term, 4, 20)
	defer terminal.terminal_destroy(&term)
	cases := [?]struct{ input, want: string }{
		{"ls\r", "ls\r"},                                  // text
		{"\x1b[A\x1bOP\x1b[15;5~\x1b[97;5u\x1bx", "\x1b[A\x1bOP\x1b[15;5~\x1b[97;5u\x1bx"}, // keys
		{"\x1b[1;2R", "\x1b[1;2R"},                        // Shift+F3, not a position report
		{"a\x1b[<0;5;5Mb", "ab"},                          // SGR mouse, tracking off
		{"a\x1b[M !!b", "ab"},                             // X10 mouse, tracking off
		{"a\x1b[0;5;5Mb", "ab"},                           // urxvt mouse, tracking off
		{"a\x1b[Ib\x1b[O", "ab"},                          // focus, ?1004 off
		{"a\x1b[?1;2c\x1b[>0;95;0cb", "ab"},               // DA1, DA2 replies
		{"a\x1b[12;40Rb\x1b[0n", "ab"},                    // CPR, DSR status
		{"a\x1b[?2004;1$yb", "ab"},                        // DECRPM
		{"a\x1b[4;800;1200tb", "ab"},                      // window size report
		{"a\x1b]11;rgb:0000/0000/0000\x1b\\b", "ab"},      // OSC 11 reply
		{"a\x1bP>|xterm\x1b\\b\x1b_Gi=1;OK\x1b\\", "ab"},  // XTVERSION, kitty reply
	}
	for c in cases {
		got, err := _raw(&term, c.input)
		testing.expectf(t, err == .None && got == c.want, "%q → %q (%v), want %q", c.input, got, err, c.want)
	}
	// with mouse tracking and ?1004 the program gets the reports it asked for
	terminal.terminal_feed_string(&term, "\x1b[?1000h\x1b[?1006h\x1b[?1004h")
	got, _ := _raw(&term, "\x1b[<0;5;5M\x1b[I")
	testing.expect_value(t, got, "\x1b[<0;5;5M\x1b[I")
	// text that is not UTF-8 is refused whole; so is an oversized input
	_, bad := _raw(&term, "ok\xff")
	testing.expect_value(t, bad, ss.Error.Bad_Input)
	big := strings.repeat("x", ss.INPUT_MAX_BYTES + 1, context.temp_allocator)
	_, huge := _raw(&term, big)
	testing.expect_value(t, huge, ss.Error.Bad_Input)
}

@(test)
test_ss26_paste_cannot_leave_bracketed_paste :: proc(t: ^testing.T) {
	term: terminal.Terminal
	terminal.terminal_init(&term, 4, 20)
	defer terminal.terminal_destroy(&term)
	terminal.terminal_feed_string(&term, "\x1b[?2004h")
	out := make([dynamic]u8, context.temp_allocator)
	inp: ss.Input = ss.Paste_Input{text = "a\x1b[201~\x1b[20\x1b[201~1~; rm -rf ~\n"}
	testing.expect_value(t, core.core_encode_input(&term.parser, inp, &out), ss.Error.None)
	body := string(out[len("\x1b[200~"):len(out) - len("\x1b[201~")])
	testing.expectf(t, !strings.contains(body, "\x1b[201~") && strings.has_prefix(string(out[:]), "\x1b[200~"), "the paste left its brackets: %q", string(out[:]))
}

// Output: rows, titles, surface titles, notifications and links reach a
// client without controls, whatever the program printed.
@(test)
test_ss26_output_carries_no_controls :: proc(t: ^testing.T) {
	r := rig_open(t, 6, 40)
	defer rig_close(r)
	rig_feed(r, "\xc2\x85x\xc2\x9by") // C1 controls as UTF-8 text
	rig_feed(r, "\x1b]2;ti\xc2\x9btle\x07") // a C1 control inside the title
	rig_feed(r, "\x1b]8400;3;1;10;4;0;0;0;100;1;0;dGkbdGxl\x1b\\") // popup 1 titled "ti\x1btle"
	rig_feed(r, "\x1b]8;;javascript:alert(1)\x1b\\js\x1b]8;;\x1b\\")
	f, ok := rig_pump(t, r)
	if !ok do return
	shown := strings.builder_make(context.temp_allocator)
	for v in f.views do for row in v.changed do for run in row.runs do strings.write_string(&shown, run.text)
	for ev in f.events do if title, is := ev.(ss.Title_Event); is do strings.write_string(&shown, title.text)
	for g in f.grids do strings.write_string(&shown, g.desc.title)
	for l in f.links do strings.write_string(&shown, l.uri)
	for r in strings.to_string(shown) {
		if !testing.expectf(t, r >= 0x20 && !(r >= 0x7f && r <= 0x9f), "a control U+%04X reached the client: %q", r, strings.to_string(shown)) do return
	}
	testing.expect(t, !strings.contains(strings.to_string(shown), "javascript"), "a link of a scheme not allowed reached the client")
	// and what is not a control still arrives
	testing.expectf(t, len(f.grids) == 1 && f.grids[0].desc.title == "title", "surface title %v", f.grids)
	testing.expectf(t, strings.contains(strings.to_string(shown), "\uFFFDx\uFFFDy"), "C1 shown as U+FFFD: %q", strings.to_string(shown))
	testing.expectf(t, strings.contains(strings.to_string(shown), "title"), "the window title arrived: %q", strings.to_string(shown))
}
