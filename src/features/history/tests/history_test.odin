package feature_history_tests

import "core:testing"
import hist ".."
import proto "../../../../packages/session_wire"
@(test)
test_complete_single :: proc(t: ^testing.T) {
	store: hist.History_Store
	hist.history_init(&store)
	defer hist.history_destroy(&store)

	ev := proto.Block_Event{
		session_id    = 1,
		block_id      = 10,
		kind          = .Complete,
		source        = .Osc133,
		command       = "ls -la",
		has_exit_code = true,
		exit_code     = 0,
		status        = .Ok,
		cwd           = "/tmp",
		started_ns    = 1000,
		ended_ns      = 2000,
		lines         = []string{"line 1", "line 2"},
	}
	hist.history_ingest(&store, ev)

	b, ok := hist.history_last(&store, 1)
	testing.expect(t, ok, "expected block found")
	testing.expect_value(t, b.id, u32(10))
	testing.expect_value(t, b.command, "ls -la")
	testing.expect_value(t, len(b.lines), 2)
	testing.expect_value(t, b.lines[0], "line 1")
	testing.expect_value(t, b.lines[1], "line 2")
	testing.expect_value(t, b.exit_code, i32(0))
	testing.expect_value(t, b.has_exit_code, true)
	testing.expect_value(t, b.status, proto.Finish_Status.Ok)
}

@(private = "file")
_feed_partials :: proc(store: ^hist.History_Store) {
	ev1 := proto.Block_Event{
		session_id = 1,
		block_id   = 1,
		kind       = .Partial,
		source     = .Osc133,
		command    = "cat file.txt",
		started_ns = 100,
		ended_ns   = 200,
		cont_tail  = true,
		lines      = []string{"first line", "hello "},
	}
	hist.history_ingest(store, ev1)

	ev2 := proto.Block_Event{
		session_id = 1,
		block_id   = 1,
		kind       = .Partial,
		source     = .Osc133,
		cont_head  = true,
		cont_tail  = true,
		lines      = []string{"world", "another line "},
	}
	hist.history_ingest(store, ev2)
}

@(test)
test_partials_and_complete_stitching :: proc(t: ^testing.T) {
	store: hist.History_Store
	hist.history_init(&store)
	defer hist.history_destroy(&store)

	_feed_partials(&store)
	_, ok1 := hist.history_last(&store, 1)
	testing.expect(t, !ok1, "open partial should not be a finished block yet")

	ev3 := proto.Block_Event{
		session_id    = 1,
		block_id      = 1,
		kind          = .Complete,
		source        = .Osc133,
		cont_head     = true,
		has_exit_code = true,
		exit_code     = 0,
		status        = .Ok,
		lines         = []string{"finished", "final line"},
	}
	hist.history_ingest(&store, ev3)

	b, ok := hist.history_last(&store, 1)
	testing.expect(t, ok, "finished block should be present")
	testing.expect_value(t, b.id, u32(1))
	testing.expect_value(t, len(b.lines), 4)
	testing.expect_value(t, b.lines[0], "first line")
	testing.expect_value(t, b.lines[1], "hello world")
	testing.expect_value(t, b.lines[2], "another line finished")
	testing.expect_value(t, b.lines[3], "final line")
}

@(test)
test_clear_events :: proc(t: ^testing.T) {
	store: hist.History_Store
	hist.history_init(&store)
	defer hist.history_destroy(&store)

	ev1 := proto.Block_Event{session_id = 1, block_id = 1, kind = .Complete, lines = []string{"foo"}}
	ev2 := proto.Block_Event{session_id = 1, block_id = 2, kind = .Complete, lines = []string{"bar"}}
	hist.history_ingest(&store, ev1)
	hist.history_ingest(&store, ev2)

	_, ok := hist.history_last(&store, 1)
	testing.expect(t, ok, "should have blocks")

	hist.history_ingest(&store, proto.Block_Event{session_id = 1, kind = .Clear})
	_, ok_after := hist.history_last(&store, 1)
	testing.expect(t, !ok_after, "clear should remove all blocks for session")
	testing.expect_value(t, store.total_bytes, 0)
}

@(test)
test_gap_events :: proc(t: ^testing.T) {
	store: hist.History_Store
	hist.history_init(&store)
	defer hist.history_destroy(&store)

	ev1 := proto.Block_Event{
		session_id = 1,
		block_id   = 1,
		kind       = .Partial,
		command    = "long running",
		lines      = []string{"partial 1"},
	}
	hist.history_ingest(&store, ev1)

	hist.history_ingest(&store, proto.Block_Event{session_id = 1, block_id = 1, kind = .Gap})

	b, ok := hist.history_last(&store, 1)
	testing.expect(t, ok, "gap should close the open block instead of dropping it")
	testing.expect_value(t, b.gap, true)
	testing.expect_value(t, b.id, u32(1))
	testing.expect_value(t, b.command, "long running")
	testing.expect_value(t, len(b.lines), 1)
	testing.expect_value(t, b.lines[0], "partial 1")
}

@(test)
test_alt_block :: proc(t: ^testing.T) {
	store: hist.History_Store
	hist.history_init(&store)
	defer hist.history_destroy(&store)

	ev := proto.Block_Event{
		session_id    = 1,
		block_id      = 5,
		kind          = .Complete,
		alt           = true,
		command       = "nvim",
		has_exit_code = true,
		exit_code     = 0,
		lines         = []string{"this line should be ignored for alt screen"},
	}
	hist.history_ingest(&store, ev)

	b, ok := hist.history_last(&store, 1)
	testing.expect(t, ok, "alt block recorded")
	testing.expect_value(t, b.alt, true)
	testing.expect_value(t, len(b.lines), 0)
	testing.expect_value(t, b.command, "nvim")
}
