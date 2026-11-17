package state_sync_tests

// SS20: a viewer keeps grid 0's history as the lines frames brought, not as
// cells; its grid holds the screen. What history costs stays within the
// history budget (D8), and history rows read back as the core's.

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"
import ss ".."
import cells "../cells"
import terminal "../../../src/core/terminal"
import grid "../../../src/core/terminal/grid"

@(private = "file")
_row_text :: proc(t: ^terminal.Terminal, r: ^grid.Row) -> string {
	if r == nil do return "<none>"
	b := strings.builder_make(context.temp_allocator)
	for c in r.cells do terminal.terminal_cell_append_utf8(&b, &t.egc_pool, c)
	return strings.trim_right_space(strings.to_string(b))
}

// _stream sends n long, styled lines through frames to the viewer.
@(private = "file")
_stream :: proc(t: ^testing.T, r: ^Rig, cm: ^cells.Cell_Mirror, alloc: mem.Allocator, n: int) -> bool {
	tail := strings.repeat("x", 140, context.temp_allocator)
	for i in 0 ..= n {
		if i < n do rig_feed(r, fmt.tprintf("\x1b[3%dm%05d\x1b[0m %s é\r\n", i % 7 + 1, i, tail))
		if i % 40 != 39 && i != n do continue // the last frame brings the viewer to the core's state
		f, ok := rig_frame(t, r)
		if !ok do return false
		{
			context.allocator = alloc
			if !testing.expect_value(t, cells.cells_apply(cm, &f), ss.Error.None) do return false
		}
		_ = ss.sync_ack(&r.sync, f.seq)
		free_all(context.temp_allocator)
	}
	return true
}

@(test)
test_ss20_viewer_grid_stays_within_the_budget :: proc(t: ^testing.T) {
	r := rig_open(t, 42, 157)
	defer rig_close(r)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	view := new(terminal.Terminal)
	defer free(view)
	cm: cells.Cell_Mirror
	{
		context.allocator = alloc
		terminal.terminal_init(view, 42, 157)
		cells.cells_init(&cm, view, alloc)
	}
	empty := track.current_memory_allocated // a Terminal's own: screen, alternate screen, tables
	ok := _stream(t, r, &cm, alloc, 10_000)
	// read the whole history back, as a search would
	for row in -view.grid.history_count ..< 0 do _ = grid.grid_get_row(&view.grid, row)
	history := track.current_memory_allocated - empty
	fmt.eprintfln("SS20 157x42 viewer: %.2f MB Terminal + %.2f MB history (%d lines)", f64(empty) / (1 << 20), f64(history) / (1 << 20), view.grid.history_count)
	testing.expectf(t, ok && history <= ss.DEFAULT_HISTORY_MAX, "history costs %.2f MB (budget %.2f MB)", f64(history) / (1 << 20), f64(ss.DEFAULT_HISTORY_MAX) / (1 << 20))
	testing.expectf(t, view.grid.history_count > 2048, "history of %d lines, more than the old 2048-row grid", view.grid.history_count)
	cells.cells_destroy(&cm)
	terminal.terminal_destroy(view)
}

@(test)
test_ss20_history_reads_back_as_the_core_has_it :: proc(t: ^testing.T) {
	r := rig_open(t, 24, 120)
	defer rig_close(r)
	view := new(terminal.Terminal)
	defer free(view)
	terminal.terminal_init(view, 24, 120)
	defer terminal.terminal_destroy(view)
	cm: cells.Cell_Mirror
	cells.cells_init(&cm, view, context.allocator)
	defer cells.cells_destroy(&cm)
	if !_stream(t, r, &cm, context.allocator, 1500) do return
	h := view.grid.history_count
	if !testing.expectf(t, h > 1000, "the viewer holds %d history lines", h) do return
	for row in -h ..< r.term.rows {
		want := _row_text(&r.term, grid.grid_get_row(&r.term.grid, row))
		got := _row_text(view, grid.grid_get_row(&view.grid, row))
		if !testing.expectf(t, want == got, "row %d: viewer %q, core %q", row, got, want) do return
	}
	a, b := grid.grid_get_row(&r.term.grid, -h), grid.grid_get_row(&view.grid, -h)
	testing.expect(t, a.cells[0].fg == b.cells[0].fg, "styles come back with the history")
}

// A flood outruns the viewer: frames come far apart, the core keeps only so
// much history, and lines it dropped before the viewer got them are gone for
// good. The viewer's history must stay one unbroken run ending at its screen
// (no islands of old lines with blank gaps between), every row as the core
// has it.
@(test)
test_ss20_history_has_no_islands_after_a_flood :: proc(t: ^testing.T) {
	r := rig_open(t, 24, 80)
	defer rig_close(r)
	view := new(terminal.Terminal)
	defer free(view)
	terminal.terminal_init(view, 24, 80)
	defer terminal.terminal_destroy(view)
	cm: cells.Cell_Mirror
	cells.cells_init(&cm, view, context.allocator)
	defer cells.cells_destroy(&cm)
	sync :: proc(t: ^testing.T, r: ^Rig, cm: ^cells.Cell_Mirror) -> bool {
		for _ in 0 ..< 400 { // a frame, then the history the core owes, until none is due
			f, ok := rig_frame(t, r)
			if !ok || !testing.expect_value(t, cells.cells_apply(cm, &f), ss.Error.None) do return false
			_ = ss.sync_ack(&r.sync, f.seq)
			free_all(context.temp_allocator)
			if !ss.sync_history_due(&r.sync) do return true
		}
		return true
	}
	line :: proc(r: ^Rig, from, to: int) {
		for i in from ..< to do rig_feed(r, fmt.tprintf("L%05d\r\n", i))
	}
	line(r, 0, 1000)
	if !sync(t, r, &cm) do return
	line(r, 1000, 9000) // far past the core's history before the next frame
	if !sync(t, r, &cm) do return
	line(r, 9000, 9500)
	if !sync(t, r, &cm) do return
	// The viewer may hold more than the core (lines it got live): what the
	// core still has matches it, and all of it counts up one line at a time.
	h := view.grid.history_count
	prev := -1
	for row in -h ..< 0 {
		got := _row_text(view, grid.grid_get_row(&view.grid, row))
		n, parsed := strconv.parse_int(strings.trim_prefix(got, "L"))
		if !testing.expectf(t, parsed && (prev < 0 || n == prev + 1), "history row %d of %d reads %q after L%05d: a gap", row, h, got, prev) do return
		prev = n
		if core := grid.grid_get_row(&r.term.grid, row); core != nil {
			want := _row_text(&r.term, core)
			if !testing.expectf(t, got == want, "row %d: viewer %q, core %q", row, got, want) do return
		}
	}
	testing.expectf(t, h >= r.term.grid.history_count, "the viewer holds %d lines, the core %d", h, r.term.grid.history_count)
}
