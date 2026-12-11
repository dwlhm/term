package terminal_tests

// V4 (Term core Spec v0, tab vt): once warm (its scrollback full), feeding
// ASCII text, SGR and cursor-movement CSI allocates nothing, through the
// allocator the terminal was made with or the context's.

import "core:mem"
import "core:strings"
import "core:testing"
import grid "../grid"
import term ".."

@(private = "file")
V4_LINE :: "\x1b[1;32mok\x1b[0m plain ascii text \x1b[2;5H\x1b[3C\x1b[1A\x1b[K\x1b[38;2;10;20;30mrgb\x1b[m\r\n"

@(test)
test_V4_warm_feed_allocates_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	tv: term.Terminal
	term.terminal_init(&tv, 24, 80, tracked)
	defer term.terminal_destroy(&tv)
	warm := strings.repeat(V4_LINE, 2 * grid.DEFAULT_SCROLLBACK, context.temp_allocator)
	defer free_all(context.temp_allocator)
	term.terminal_feed_string(&tv, warm) // the scrollback fills: every block it needs exists

	before := track.total_allocation_count
	context.allocator = tracked
	for _ in 0 ..< 100 do term.terminal_feed_string(&tv, V4_LINE)
	testing.expectf(t, track.total_allocation_count == before, "%d allocations after warm-up", track.total_allocation_count - before)
}
