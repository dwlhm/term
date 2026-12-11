package feature_history_tests

import "core:mem"
import "core:testing"
import hist ".."
import proto "../../../../packages/session_wire"
@(test)
test_limits_drop_oldest :: proc(t: ^testing.T) {
	store: hist.History_Store
	hist.history_init(&store, hist.History_Opts{max_blocks_per_session = 3})
	defer hist.history_destroy(&store)

	for i in 1..=5 {
		hist.history_ingest(&store, proto.Block_Event{
			session_id = 1,
			block_id   = u32(i),
			kind       = .Complete,
			command    = "cmd",
			lines      = []string{"line"},
		})
	}

	testing.expect_value(t, store.dropped_session_cap, 2)
	meta := hist.history_list(&store, 1)
	defer delete(meta, context.temp_allocator)
	testing.expect_value(t, len(meta), 3)
	testing.expect_value(t, meta[0].id, u32(3))
	testing.expect_value(t, meta[1].id, u32(4))
	testing.expect_value(t, meta[2].id, u32(5))
}

@(test)
test_bytes_limit_drop_oldest :: proc(t: ^testing.T) {
	store: hist.History_Store
	hist.history_init(&store, hist.History_Opts{max_total_bytes = 400})
	defer hist.history_destroy(&store)

	for i in 1..=4 {
		hist.history_ingest(&store, proto.Block_Event{
			session_id = 1,
			block_id   = u32(i),
			kind       = .Complete,
			command    = "some longer command string to consume bytes",
			lines      = []string{"line 1 with lots of data", "line 2 with even more data"},
		})
	}

	testing.expect(t, store.dropped_bytes_cap > 0, "should drop oldest due to byte cap")
	testing.expect(t, store.total_bytes <= store.opts.max_total_bytes, "total bytes within cap")
}

@(test)
test_duplicate_or_older_id_ignored :: proc(t: ^testing.T) {
	store: hist.History_Store
	hist.history_init(&store)
	defer hist.history_destroy(&store)

	hist.history_ingest(&store, proto.Block_Event{session_id = 1, block_id = 5, kind = .Complete, command = "first"})
	hist.history_ingest(&store, proto.Block_Event{session_id = 1, block_id = 5, kind = .Complete, command = "dup"})
	hist.history_ingest(&store, proto.Block_Event{session_id = 1, block_id = 3, kind = .Complete, command = "older"})

	testing.expect_value(t, store.ignored_duplicate_id, 2)
	b, ok := hist.history_last(&store, 1)
	testing.expect(t, ok, "has block")
	testing.expect_value(t, b.id, u32(5))
	testing.expect_value(t, b.command, "first")
}

@(test)
test_query_nth_by_id_list :: proc(t: ^testing.T) {
	store: hist.History_Store
	hist.history_init(&store)
	defer hist.history_destroy(&store)

	hist.history_ingest(&store, proto.Block_Event{session_id = 1, block_id = 10, kind = .Complete, command = "c10"})
	hist.history_ingest(&store, proto.Block_Event{session_id = 1, block_id = 20, kind = .Complete, command = "c20"})
	hist.history_ingest(&store, proto.Block_Event{session_id = 1, block_id = 30, kind = .Complete, command = "c30"})

	b1, ok1 := hist.history_nth(&store, 1, 1)
	testing.expect(t, ok1 && b1.id == 30, "nth 1 is last (30)")

	b2, ok2 := hist.history_nth(&store, 1, 2)
	testing.expect(t, ok2 && b2.id == 20, "nth 2 is 20")

	b3, ok3 := hist.history_nth(&store, 1, 3)
	testing.expect(t, ok3 && b3.id == 10, "nth 3 is 10")

	_, ok4 := hist.history_nth(&store, 1, 4)
	testing.expect(t, !ok4, "nth 4 out of bounds")

	bid, ok_id := hist.history_by_id(&store, 1, 20)
	testing.expect(t, ok_id && bid.command == "c20", "by_id found")

	list := hist.history_list(&store, 1)
	defer delete(list, context.temp_allocator)
	testing.expect_value(t, len(list), 3)
	testing.expect_value(t, list[0].id, u32(10))
	testing.expect_value(t, list[1].id, u32(20))
	testing.expect_value(t, list[2].id, u32(30))
}

@(test)
test_forget_and_leak_free :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	{
		store: hist.History_Store
		hist.history_init(&store, {}, mem.tracking_allocator(&track))

		hist.history_ingest(&store, proto.Block_Event{session_id = 1, block_id = 1, kind = .Complete, command = "s1"})
		hist.history_ingest(&store, proto.Block_Event{session_id = 2, block_id = 1, kind = .Complete, command = "s2"})

		hist.history_forget(&store, 1)
		_, ok1 := hist.history_last(&store, 1)
		testing.expect(t, !ok1, "session 1 forgotten")

		_, ok2 := hist.history_last(&store, 2)
		testing.expect(t, ok2, "session 2 still exists")

		hist.history_destroy(&store)
	}

	testing.expect_value(t, len(track.allocation_map), 0)
	for _, entry in track.allocation_map {
		testing.expectf(t, false, "leaked %d bytes at %v", entry.size, entry.location)
	}
}
