package terminal_tests

// Regression tests for oversized control strings.
//
// OSC and APC payloads used to be stored in fixed 512-byte / silently truncated
// buffers, which cut clipboard transfers (OSC 52) and hyperlinks in half while
// still delivering the fragment to the consumer.

import "core:strings"
import "core:testing"
import term ".."
import parser "../parser"

_osc_capture :: struct {
	id:      int,
	payload: string,
	calls:   int,
	scratch: [dynamic]u8,
}

_osc_capture_proc :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	capture := (^_osc_capture)(user_data)
	capture.id = osc_id
	capture.calls += 1
	clear(&capture.scratch)
	append(&capture.scratch, ..transmute([]u8)payload)
	capture.payload = string(capture.scratch[:])
	return true
}

@test
test_osc_payload_not_truncated :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 6, 40)
	defer term.terminal_destroy(&terminal)

	capture: _osc_capture
	defer delete(capture.scratch)
	term.terminal_register_osc(&terminal, 52, _osc_capture_proc, &capture)

	body := strings.repeat("A", 8192, context.temp_allocator)
	sequence := strings.concatenate({"\x1b]52;c;", body, "\x1b\\"}, context.temp_allocator)
	term.terminal_feed_string(&terminal, sequence)

	testing.expect_value(t, capture.calls, 1)
	testing.expect_value(t, capture.id, 52)
	// Payload excludes the "52;" prefix, so "c;" + body.
	testing.expect_value(t, len(capture.payload), len(body) + 2)
	testing.expect(t, strings.has_suffix(capture.payload, body), "the tail of a long OSC payload must survive")
}

@test
test_osc_overflow_is_dropped_whole :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 6, 40)
	defer term.terminal_destroy(&terminal)

	capture: _osc_capture
	defer delete(capture.scratch)
	term.terminal_register_osc(&terminal, 52, _osc_capture_proc, &capture)

	oversized := strings.repeat("B", parser.MAX_OSC_BUFFER + 32, context.temp_allocator)
	sequence := strings.concatenate({"\x1b]52;c;", oversized, "\x1b\\"}, context.temp_allocator)
	term.terminal_feed_string(&terminal, sequence)

	testing.expect_value(t, capture.calls, 0)

	// The parser must recover and deliver the next well-formed sequence.
	term.terminal_feed_string(&terminal, "\x1b]52;c;QUJD\x1b\\")
	testing.expect_value(t, capture.calls, 1)
	testing.expect_value(t, capture.payload, "c;QUJD")
}

@test
test_osc_terminated_by_bel_and_st :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 6, 40)
	defer term.terminal_destroy(&terminal)

	capture: _osc_capture
	defer delete(capture.scratch)
	term.terminal_register_osc(&terminal, 0, _osc_capture_proc, &capture)

	term.terminal_feed_string(&terminal, "\x1b]0;title-bel\x07")
	testing.expect_value(t, capture.calls, 1)
	testing.expect_value(t, capture.payload, "title-bel")

	term.terminal_feed_string(&terminal, "\x1b]0;title-st\x1b\\")
	testing.expect_value(t, capture.calls, 2)
	testing.expect_value(t, capture.payload, "title-st")
}

@test
test_osc_chunk_split_abort_and_exact_limit :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 6, 40)
	defer term.terminal_destroy(&terminal)

	capture: _osc_capture
	defer delete(capture.scratch)
	term.terminal_register_osc(&terminal, 52, _osc_capture_proc, &capture)

	// Split across chunks: body split and ST split between ESC and '\'.
	term.terminal_feed_string(&terminal, "\x1b]52;c;")
	term.terminal_feed_string(&terminal, "QUJD")
	term.terminal_feed_string(&terminal, "\x1b")
	testing.expect_value(t, capture.calls, 0)
	term.terminal_feed_string(&terminal, "\\")
	testing.expect_value(t, capture.calls, 1)
	testing.expect_value(t, capture.payload, "c;QUJD")

	// Empty OSC is ignored without affecting subsequent sequences.
	term.terminal_feed_string(&terminal, "\x1b]\x07\x1b]\x1b\\")
	testing.expect_value(t, capture.calls, 1)

	// CAN (0x18) and SUB (0x1A) abort an in-progress OSC.
	term.terminal_feed_string(&terminal, "\x1b]52;c;aborted\x18\x1b]52;c;ok1\x07")
	testing.expect_value(t, capture.calls, 2)
	testing.expect_value(t, capture.payload, "c;ok1")
	term.terminal_feed_string(&terminal, "\x1b]52;c;aborted\x1a\x1b]52;c;ok2\x1b\\")
	testing.expect_value(t, capture.calls, 3)
	testing.expect_value(t, capture.payload, "c;ok2")

	// ESC followed by non-'\' aborts OSC and starts a new Escape sequence.
	term.terminal_feed_string(&terminal, "\x1b]52;c;dropped\x1b[31mX")
	testing.expect_value(t, capture.calls, 3)
	testing.expect_value(t, term.terminal_get_cell(&terminal, 0, 0).char, rune('X'))

	// Exact MAX_OSC_BUFFER bytes is accepted; MAX_OSC_BUFFER + 1 is dropped whole.
	prefix :: "52;c;"
	exact_body := strings.repeat("Z", parser.MAX_OSC_BUFFER - len(prefix), context.temp_allocator)
	term.terminal_feed_string(&terminal, strings.concatenate({"\x1b]", prefix, exact_body, "\x07"}, context.temp_allocator))
	testing.expect_value(t, capture.calls, 4)
	testing.expect_value(t, len(capture.payload), parser.MAX_OSC_BUFFER - len("52;"))

	over_body := strings.repeat("Z", parser.MAX_OSC_BUFFER - len(prefix) + 1, context.temp_allocator)
	term.terminal_feed_string(&terminal, strings.concatenate({"\x1b]", prefix, over_body, "\x07"}, context.temp_allocator))
	testing.expect_value(t, capture.calls, 4)
}
