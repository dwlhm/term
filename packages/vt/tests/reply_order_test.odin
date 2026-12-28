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

// V6 async case: DA1 + Clipboard_Read #1 + DSR + Clipboard_Read #2 + CPR.
// Even when #2 is answered before #1, replies leave in exact query order.
@(test)
test_V6_async_clipboard_read_preserves_query_order :: proc(t: ^testing.T) {
	tv: term.Terminal
	term.terminal_init(&tv, 24, 80)
	defer term.terminal_destroy(&tv)
	defer free_all(context.temp_allocator)
	term.terminal_set_clipboard_read(&tv, true)

	// Measure individual synchronous replies for exact comparison.
	da1, dsr, cpr := make([dynamic]u8, context.temp_allocator), make([dynamic]u8, context.temp_allocator), make([dynamic]u8, context.temp_allocator)
	term.terminal_feed_string(&tv, "\x1b[c")
	_drain(&tv, &da1)
	term.terminal_feed_string(&tv, "\x1b[5n")
	_drain(&tv, &dsr)
	term.terminal_feed_string(&tv, "\x1b[6n")
	_drain(&tv, &cpr)

	// Feed interleaved sync + async queries in one chunk.
	term.terminal_feed_string(&tv, "\x1b[c\x1b]52;c;?\x07\x1b[5n\x1b]52;p;?\x1b\\\x1b[6n")

	// Extract the two Clipboard_Read requests.
	events := make([dynamic]term.Terminal_Event, context.temp_allocator)
	term.vt_take_effects(&tv, &events)
	req1, req2: term.Request_Id
	for ev in events {
		if cr, is_cr := ev.(term.Clipboard_Read); is_cr {
			if req1 == 0 {
				req1 = cr.req
				cr_copy := cr
				testing.expect_value(t, term.clipboard_read_selection(&cr_copy), "c")
			} else {
				req2 = cr.req
				cr_copy := cr
				testing.expect_value(t, term.clipboard_read_selection(&cr_copy), "p")
			}
		}
		term.terminal_event_free(&tv, ev)
	}
	if !testing.expect(t, req1 != 0 && req2 != 0 && req1 != req2, "two distinct Request_Ids") do return

	// Before answering: only DA1 drains; DSR and CPR stay held behind req1.
	got := make([dynamic]u8, context.temp_allocator)
	_drain(&tv, &got)
	testing.expect_value(t, string(got[:]), string(da1[:]))

	// Answer req2 FIRST (out of order): nothing drains yet because req1 is ahead.
	testing.expect(t, term.vt_answer(&tv, req2, transmute([]u8)string("two")))
	clear(&got)
	_drain(&tv, &got)
	testing.expect_value(t, len(got), 0)

	// Answer req1: req1 reply + DSR + req2 reply + CPR drain in exact stream order!
	testing.expect(t, term.vt_answer(&tv, req1, transmute([]u8)string("one")))
	// Answering the same req twice returns false.
	testing.expect(t, !term.vt_answer(&tv, req1, transmute([]u8)string("dup")))

	_drain(&tv, &got)
	want := fmt.tprintf("\x1b]52;c;b25l\x07%s\x1b]52;p;dHdv\x1b\\%s", string(dsr[:]), string(cpr[:]))
	testing.expect_value(t, string(got[:]), want)
}

// Denying an async Clipboard_Read emits no OSC 52 reply and unblocks replies behind it.
@(test)
test_V6_async_clipboard_read_denied_unblocks_replies :: proc(t: ^testing.T) {
	tv: term.Terminal
	term.terminal_init(&tv, 24, 80)
	defer term.terminal_destroy(&tv)
	defer free_all(context.temp_allocator)
	term.terminal_set_clipboard_read(&tv, true)

	term.terminal_feed_string(&tv, "\x1b[c\x1b]52;c;?\x07\x1b[5n")
	events := make([dynamic]term.Terminal_Event, context.temp_allocator)
	term.vt_take_effects(&tv, &events)
	req: term.Request_Id
	for ev in events {
		if cr, is_cr := ev.(term.Clipboard_Read); is_cr do req = cr.req
		term.terminal_event_free(&tv, ev)
	}
	if !testing.expect(t, req != 0, "Clipboard_Read emitted") do return

	got := make([dynamic]u8, context.temp_allocator)
	_drain(&tv, &got)
	testing.expect(t, len(got) > 0 && !strings.contains(string(got[:]), "\x1b[0n"), "DSR held behind pending read")

	testing.expect(t, term.vt_answer(&tv, req, nil, allow = false))
	clear(&got)
	_drain(&tv, &got)
	testing.expect_value(t, string(got[:]), "\x1b[0n")
}

// Security default: OSC 52 "?" is ignored when clipboard read is not enabled,
// and never stalls subsequent queries.
@(test)
test_clipboard_read_blocked_by_default :: proc(t: ^testing.T) {
	tv: term.Terminal
	term.terminal_init(&tv, 24, 80)
	defer term.terminal_destroy(&tv)
	defer free_all(context.temp_allocator)

	term.terminal_feed_string(&tv, "\x1b[c\x1b]52;c;?\x07\x1b[5n")
	events := make([dynamic]term.Terminal_Event, context.temp_allocator)
	term.vt_take_effects(&tv, &events)
	testing.expect_value(t, len(events), 0)

	got := make([dynamic]u8, context.temp_allocator)
	_drain(&tv, &got)
	testing.expect(t, strings.has_suffix(string(got[:]), "\x1b[0n"), "DSR not stalled when clipboard read disabled")
}
