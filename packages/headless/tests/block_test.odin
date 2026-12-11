package headless_tests

// Command blocks: a running command's output that scrolls off comes out in
// Partial blocks of at most BLOCK_CAP_LINES, then a Complete; and an open
// block that keeps reaching its cap holds no more memory each time (its
// buffers are reused, the outputs' copies freed once taken).

import "core:mem"
import "core:strings"
import "core:testing"
import proto "../../session_wire"
import hl ".."

@(private = "file")
BID :: 9

@(private = "file")
PARTIALS :: 50

@(test)
test_block_partials_then_complete_hold_no_memory :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	e := new(hl.Engine)
	defer free(e)
	if !testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}, mem.tracking_allocator(&track)) == .None) do return
	defer hl.engine_destroy(e)
	defer free_all(context.temp_allocator)
	testing.expect(t, hl.engine_add(e, BID, {cols = 20, rows = 4}, {}, {}, 0) != nil)

	now := i64(1)
	_ = hl.engine_pty_data(e, BID, transmute([]u8)string("\x1b]133;A\x07$ \x1b]133;B\x07yes\x1b]133;C\x07\r\n"), now)
	chunk := strings.repeat("x\r\n", hl.BLOCK_CAP_LINES, context.temp_allocator)
	partials, held_after_first := 0, 0
	for i in 0 ..< PARTIALS {
		now += 1
		_ = hl.engine_pty_data(e, BID, transmute([]u8)chunk, now)
		for b in _blocks(e) {
			testing.expect_value(t, b.kind, proto.Block_Kind.Partial)
			testing.expect(t, len(b.lines) <= hl.BLOCK_CAP_LINES, "a partial holds at most BLOCK_CAP_LINES")
			partials += 1
		}
		held := int(track.current_memory_allocated)
		if i == 0 do held_after_first = held
		else do testing.expectf(t, held <= held_after_first, "partial %d: the engine holds %d bytes, %d after the first", i, held, held_after_first)
	}
	testing.expect(t, partials >= PARTIALS - 1, "the cap cut the output into partials")

	now += 1
	_ = hl.engine_pty_data(e, BID, transmute([]u8)string("\x1b]133;D;0\x07"), now)
	got := _blocks(e) // the rows still on screen may fill one more partial first
	if !testing.expect(t, len(got) >= 1, "the finish sends the block") do return
	for g in got[:len(got) - 1] do testing.expect_value(t, g.kind, proto.Block_Kind.Partial)
	last := got[len(got) - 1]
	testing.expect_value(t, last.kind, proto.Block_Kind.Complete)
	testing.expect(t, last.block_id == 1 && last.has_exit_code && last.exit_code == 0, "the block completes with its exit code")
}

@(private = "file")
_blocks :: proc(e: ^hl.Engine) -> []proto.Block_Event {
	d := Drained{answers = make([dynamic]hl.Answer, context.temp_allocator), notices = make([dynamic]hl.Notice, context.temp_allocator), states = make([dynamic]hl.Output, context.temp_allocator)}
	drain(e, nil, &d)
	out := make([dynamic]proto.Block_Event, context.temp_allocator)
	for o in d.states do if b, is := o.(hl.Block); is do append(&out, b.event)
	return out[:]
}
