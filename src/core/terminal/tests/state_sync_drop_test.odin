package terminal_tests

// Frames dropped with a slow viewer's backlog never reach it, so it never
// acknowledges them: once their loss is recorded they are not in flight, and
// the core keeps sending (a new epoch), however many were lost.

import "core:testing"
import ss "../../../../packages/state_sync"
import build "../../../../packages/state_sync/build"
import terminal "../"

@(test)
test_frames_lost_with_a_backlog_are_not_in_flight :: proc(t: ^testing.T) {
	term: terminal.Terminal
	terminal.terminal_init(&term, 4, 20)
	defer terminal.terminal_destroy(&term)
	s: ss.Attach_Sync
	ss.sync_init(&s, {.State_Sync}, {0, ss.DEFAULT_HISTORY_MAX})
	defer ss.sync_destroy(&s)
	for i in 0 ..< 3 {
		may, _ := ss.sync_may_send(&s)
		if !testing.expectf(t, may, "frame %d may go out", i + 1) do return
		f: ss.Frame
		testing.expect_value(t, build.frame_build(&term, &s, &f, context.temp_allocator), ss.Error.None)
		_ = ss.sync_lost(&s) // the push failed: this frame and the backlog are gone
	}
	terminal.terminal_feed_string(&term, "news")
	may, _ := ss.sync_may_send(&s)
	testing.expectf(t, may && s.full, "the next frame goes out as a new epoch (last_seq %d, acked %d)", s.last_seq, s.acked)
}
