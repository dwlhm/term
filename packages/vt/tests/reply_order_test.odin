package terminal_tests

// V6 (Term core Spec v0, tab vt): replies leave in the order their queries
// came in the stream, each whole, however many one chunk holds. (Reading the
// clipboard, the asynchronous case of the law, is refused by OSC 52 here.)

import "core:fmt"
import "core:strings"
import "core:testing"
import term ".."
import parser "../parser"

@(private = "file")
V6_ROUNDS :: 400

// One round: DA1, DSR status, CPR, DA2; the cursor moves so each CPR differs.
@(private = "file")
_round :: proc(b: ^strings.Builder, i: int) {
	fmt.sbprintf(b, "\x1b[%d;%dH\x1b[c\x1b[5n\x1b[6n\x1b[>c", 1 + i % 20, 1 + i % 70)
}

@(test)
test_V6_replies_in_query_order_whole :: proc(t: ^testing.T) {
	tv: term.Terminal
	term.terminal_init(&tv, 24, 80)
	defer term.terminal_destroy(&tv)
	defer free_all(context.temp_allocator)

	// What one round answers, alone.
	one := make([dynamic]u8, context.temp_allocator)
	expect := strings.builder_make(context.temp_allocator)
	stream := strings.builder_make(context.temp_allocator)
	for i in 0 ..< V6_ROUNDS {
		r := strings.builder_make(context.temp_allocator)
		_round(&r, i)
		term.terminal_feed_string(&tv, strings.to_string(r))
		clear(&one)
		_drain(&tv, &one)
		strings.write_bytes(&expect, one[:])
		_round(&stream, i)
	}
	// Every round in one chunk: the same replies, in the same order.
	got := make([dynamic]u8, context.temp_allocator)
	term.terminal_feed_string(&tv, strings.to_string(stream))
	_drain(&tv, &got)
	want := strings.to_string(expect)
	testing.expectf(t, string(got[:]) == want, "one chunk of %d rounds answered %d bytes, rounds alone %d", V6_ROUNDS, len(got), len(want))
}

@(private = "file")
_drain :: proc(tv: ^term.Terminal, out: ^[dynamic]u8) {
	buf: [256]u8
	for {
		n := term.terminal_drain_response(tv, buf[:])
		if n <= 0 do return
		append(out, ..buf[:n])
	}
}

// Past parser.RESPONSE_MAX_BYTES a reply is dropped whole and counted: what
// the program gets is whole replies only.
@(test)
test_V6_a_reply_past_the_cap_is_dropped_whole_and_counted :: proc(t: ^testing.T) {
	tv: term.Terminal
	term.terminal_init(&tv, 24, 80)
	defer term.terminal_destroy(&tv)
	defer free_all(context.temp_allocator)
	reply := make([dynamic]u8, context.temp_allocator)
	term.terminal_feed_string(&tv, "\x1b[5n")
	_drain(&tv, &reply) // one DSR status reply
	queries := parser.RESPONSE_MAX_BYTES / len(reply) + 10
	term.terminal_feed_string(&tv, strings.repeat("\x1b[5n", queries, context.temp_allocator))
	got := make([dynamic]u8, context.temp_allocator)
	_drain(&tv, &got)
	testing.expect_value(t, len(got) % len(reply), 0)
	testing.expect(t, tv.parser.responses_dropped > 0, "the replies past the cap are counted")
	testing.expect_value(t, len(got) / len(reply) + int(tv.parser.responses_dropped), queries)
}
