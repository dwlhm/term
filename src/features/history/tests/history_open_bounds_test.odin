package feature_history_tests

import "core:fmt"
import "core:mem"
import "core:testing"
import hist ".."
import proto "../../session_proto"

@(private = "file")
_stream_partials :: proc(t: ^testing.T, store: ^hist.History_Store) {
	for i in 1..=10000 {
		line := fmt.tprintf("line %d with some content to consume bytes", i)
		ev := proto.Block_Event{
			session_id = 1,
			block_id   = 1,
			kind       = .Partial,
			command    = "long-stream",
			lines      = []string{line},
		}
		hist.history_ingest(store, ev)

		sh := store.sessions[1]
		testing.expect(t, sh != nil && sh.has_open_block, "session has open block")
		testing.expect(
			t,
			sh.open.open_bytes <= store.opts.max_block_bytes,
			"open block bytes exceeds max_block_bytes",
		)
		testing.expect(
			t,
			store.total_bytes <= store.opts.max_total_bytes,
			"total bytes exceeds max_total_bytes during stream",
		)
	}
}

@(test)
test_open_block_bounded_ten_thousand_partials :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	{
		store: hist.History_Store
		hist.history_init(
			&store,
			hist.History_Opts{max_total_bytes = 32 * 1024, max_block_bytes = 16 * 1024},
			mem.tracking_allocator(&track),
		)

		_stream_partials(t, &store)
		sh := store.sessions[1]
		testing.expect(t, sh.open.truncated, "open block must be marked truncated")
		testing.expect(t, store.dropped_open_lines > 0, "must drop open lines")
		last_idx := len(sh.open.lines) - 1
		testing.expect(t, last_idx >= 0, "open block still has lines")
		expected_last := "line 10000 with some content to consume bytes"
		testing.expect_value(t, sh.open.lines[last_idx], expected_last)

		ev_comp := proto.Block_Event{session_id = 1, block_id = 1, kind = .Complete, has_exit_code = true, exit_code = 0, status = .Ok}
		hist.history_ingest(&store, ev_comp)

		b, ok := hist.history_last(&store, 1)
		testing.expect(t, ok, "block completed")
		testing.expect(t, b.truncated, "finished block inherits truncated = true")
		testing.expect_value(t, b.lines[len(b.lines) - 1], expected_last)

		_assert_total_bytes_accounting(t, &store)
		hist.history_destroy(&store)
	}

	testing.expect_value(t, len(track.allocation_map), 0)
}

@(private = "file")
_assert_total_bytes_accounting :: proc(t: ^testing.T, store: ^hist.History_Store) {
	sum_bytes := 0
	node := store.head_order
	for node != nil {
		sum_bytes += node.block.byte_size
		node = node.next_order
	}
	testing.expect_value(t, store.total_bytes, sum_bytes)
}

@(test)
test_clear_in_middle_of_open_block :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	{
		store: hist.History_Store
		hist.history_init(&store, {}, mem.tracking_allocator(&track))

		ev := proto.Block_Event{
			session_id = 1,
			block_id   = 1,
			kind       = .Partial,
			command    = "yes",
			lines      = []string{"y", "y", "y"},
		}
		hist.history_ingest(&store, ev)
		testing.expect(t, store.total_bytes > 0, "open block contributes to total_bytes")

		hist.history_ingest(&store, proto.Block_Event{session_id = 1, kind = .Clear})
		testing.expect_value(t, store.total_bytes, 0)

		hist.history_destroy(&store)
	}

	testing.expect_value(t, len(track.allocation_map), 0)
}
