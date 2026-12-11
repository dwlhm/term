package feature_history_tests

// An open block keeps its lines in one buffer: a partial of many lines costs a
// few allocations, not one per line, and trimming the oldest lines keeps the
// newest ones in order, whole, across cont_head/cont_tail joins and a close.

import "core:fmt"
import "core:mem"
import "core:testing"
import hist ".."
import proto "../../../../packages/session_wire"
@(test)
test_partial_allocations_do_not_grow_with_its_lines :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	store: hist.History_Store
	hist.history_init(&store, hist.History_Opts{max_block_bytes = 4 * 1024 * 1024, max_total_bytes = 8 * 1024 * 1024}, mem.tracking_allocator(&track))
	defer hist.history_destroy(&store)

	lines := make([]string, 65536, context.temp_allocator)
	for &l in lines do l = "y"
	ev := proto.Block_Event{session_id = 1, block_id = 1, kind = .Partial, lines = lines}
	hist.history_ingest(&store, ev) // first: the session and the buffers
	before := track.total_allocation_count
	for _ in 1..=8 do hist.history_ingest(&store, ev) // trims once the block is over its bound
	per_event := (track.total_allocation_count - before) / 8
	testing.expectf(t, per_event < 64, "a partial of 65536 lines made %d allocations", per_event)
}

@(test)
test_trimmed_open_block_keeps_the_newest_lines_whole_and_in_order :: proc(t: ^testing.T) {
	store: hist.History_Store
	// each line "line-NNNNNN" is 11 bytes + one string header in the budget
	per_line := 11 + size_of(string)
	hist.history_init(&store, hist.History_Opts{max_block_bytes = 100 * per_line, max_total_bytes = 1024 * 1024})
	defer hist.history_destroy(&store)

	next := 0
	batch :: proc(next: ^int, n: int) -> []string {
		out := make([]string, n, context.temp_allocator)
		for &l in out {
			l = fmt.tprintf("line-%06d", next^)
			next^ += 1
		}
		return out
	}
	for _ in 0 ..< 30 {
		hist.history_ingest(&store, {session_id = 1, block_id = 7, kind = .Partial, lines = batch(&next, 17)})
		// every line still open, compacted or not, is whole and in order
		o := &store.sessions[1].open
		for k in o.first ..< len(o.ends) {
			from := o.ends[k - 1] if k > 0 else 0
			want := fmt.tprintf("line-%06d", next - (len(o.ends) - k))
			if !testing.expectf(t, string(o.text[from:o.ends[k]]) == want, "open line %d: got %q, want %q", k, string(o.text[from:o.ends[k]]), want) do return
		}
	}
	// a line split across two events: "line-" ends one, "XXXXXX" starts the next
	hist.history_ingest(&store, {session_id = 1, block_id = 7, kind = .Partial, lines = {"line-"}, cont_tail = true})
	hist.history_ingest(&store, {session_id = 1, block_id = 7, kind = .Complete, lines = {fmt.tprintf("%06d", next)}, cont_head = true})
	next += 1

	b, ok := hist.history_last(&store, 1)
	if !testing.expect(t, ok, "the block closed") do return
	testing.expect(t, b.truncated, "the oldest lines were trimmed")
	testing.expect(t, len(b.lines) > 0 && len(b.lines) <= 100, "the block keeps at most its bound")
	first := next - len(b.lines)
	for line, i in b.lines {
		want := fmt.tprintf("line-%06d", first + i)
		if !testing.expectf(t, line == want, "line %d: got %q, want %q", i, line, want) do break
	}
}
