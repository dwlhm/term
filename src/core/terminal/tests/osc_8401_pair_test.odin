package terminal_tests

import "core:fmt"
import "core:testing"
import term "../"
import extension "../extension"

Pair_Capture :: struct {
	called: int,
	last:   [extension.E2E_PUBLIC_SIZE]u8,
}

_pair_sink :: proc(user_data: rawptr, public: [extension.E2E_PUBLIC_SIZE]u8) {
	cap := (^Pair_Capture)(user_data)
	if cap == nil do return
	cap.called += 1
	cap.last = public
}

@(test)
test_E_I5_osc_8401_pair_reaches_sink :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 24, 80)
	defer term.terminal_destroy(&terminal)

	cap := Pair_Capture{}
	ctx := extension.E2E_Pair_Context{sink = _pair_sink, user_data = rawptr(&cap)}
	term.terminal_register_osc(&terminal, extension.OSC_TERM_E2E, extension.osc_8401_handler, rawptr(&ctx))

	term.terminal_feed_string(&terminal, "\x1b]8401;pair;AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=\x1b\\")
	testing.expect_value(t, cap.called, 1)
	for i in 0..<extension.E2E_PUBLIC_SIZE {
		testing.expect_value(t, cap.last[i], u8(i))
	}
	testing.expect_value(t, ctx.discarded, u32(0))

	buf: [256]u8
	testing.expect_value(t, term.terminal_drain_response(&terminal, buf[:]), 0)
}

@(test)
test_E_I5_osc_8401_other_payloads_are_discarded :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 24, 80)
	defer term.terminal_destroy(&terminal)

	cap := Pair_Capture{}
	ctx := extension.E2E_Pair_Context{sink = _pair_sink, user_data = rawptr(&cap)}
	term.terminal_register_osc(&terminal, extension.OSC_TERM_E2E, extension.osc_8401_handler, rawptr(&ctx))

	for payload in ([?]string{
		"f;AQID",
		"pair;AQID",
		"pair;not@base64",
		"pair;",
		"",
	}) {
		term.terminal_feed_string(&terminal, fmt.aprintf("\x1b]8401;%s\x1b\\", payload, allocator = context.temp_allocator))
	}
	testing.expect_value(t, cap.called, 0)
	testing.expect_value(t, ctx.discarded, u32(5))

	buf: [256]u8
	testing.expect_value(t, term.terminal_drain_response(&terminal, buf[:]), 0)
}

@(test)
test_E_I5_osc_8401_sink_absent_stays_inert :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 24, 80)
	defer term.terminal_destroy(&terminal)

	ctx := extension.E2E_Pair_Context{}
	term.terminal_register_osc(&terminal, extension.OSC_TERM_E2E, extension.osc_8401_handler, rawptr(&ctx))
	term.terminal_feed_string(&terminal, "\x1b]8401;pair;AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=\x1b\\")
	testing.expect_value(t, ctx.discarded, u32(0))

	buf: [256]u8
	testing.expect_value(t, term.terminal_drain_response(&terminal, buf[:]), 0)
}
