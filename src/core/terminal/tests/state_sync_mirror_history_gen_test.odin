package terminal_tests

// A history row the core sends again with a new gen replaces the one the
// mirror holds (as the core's own and the GUI's Cell_Mirror do): a line that
// changed after the mirror first got it never stays stale.

import "core:strings"
import "core:testing"
import ss "../../../../packages/state_sync"
import build "../../../../packages/state_sync/build"
import terminal "../"

@(private = "file")
_text :: proc(row: ss.Row) -> string {
	b := strings.builder_make(context.temp_allocator)
	for run in row.runs do strings.write_string(&b, run.text)
	return strings.to_string(b)
}

@(private = "file")
_pump :: proc(t: ^testing.T, term: ^terminal.Terminal, s: ^ss.Attach_Sync, m: ^ss.Screen_Mirror) {
	f: ss.Frame
	testing.expect_value(t, build.frame_build(term, s, &f, context.temp_allocator), ss.Error.None)
	testing.expect_value(t, ss.mirror_apply(m, &f), ss.Error.None)
	testing.expect_value(t, ss.sync_ack(s, f.seq), ss.Error.None)
}

@(test)
test_a_history_row_with_a_new_gen_replaces_the_held_one :: proc(t: ^testing.T) {
	term: terminal.Terminal
	terminal.terminal_init(&term, 3, 20)
	defer terminal.terminal_destroy(&term)
	s: ss.Attach_Sync
	m: ss.Screen_Mirror
	budget := ss.History_Budget{0, ss.DEFAULT_HISTORY_MAX}
	ss.sync_init(&s, {.State_Sync, .History}, budget)
	defer ss.sync_destroy(&s)
	ss.mirror_init(&m, budget)
	defer ss.mirror_destroy(&m)
	terminal.terminal_feed_string(&term, "AAA\r\nBBB\r\n") // line 2: the blank bottom row
	_pump(t, &term, &s, &m)
	terminal.terminal_feed_string(&term, "CCC\r\nD\r\nE\r\nF") // CCC on line 2, then scrolled off
	_pump(t, &term, &s, &m)
	_pump(t, &term, &s, &m)
	row, held := ss.mirror_line(&m, 0, 2)
	testing.expectf(t, held && _text(row) == "CCC", "line 2 holds what the core wrote there: %q (held %v)", _text(row), held)
}
