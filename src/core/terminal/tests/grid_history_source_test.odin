package terminal_tests

// A grid whose history comes from a source (a state-sync viewer, SS20): the
// ring holds the screen only, history rows are made on demand and cached.

import "core:testing"
import cell "../cell"
import grid "../grid"

@(private = "file")
_Source :: struct {
	fetched: int,
}

// line n shows the letter 'a' + n % 26 in its first cell.
@(private = "file")
_fetch :: proc(user: rawptr, line: i64, dst: ^grid.Row) -> bool {
	s := (^_Source)(user)
	s.fetched += 1
	if line < 0 do return false
	c := cell.CELL_DEFAULT
	c.char = 'a' + rune(line % 26)
	dst.cells[0] = c
	dst.occ = 1
	return true
}

@(test)
test_grid_history_source_makes_history_on_demand :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.grid_init(&g, 4, 10)
	defer grid.grid_destroy(&g)
	src: _Source
	grid.grid_set_history_source(&g, {fetch = _fetch, user = &src})
	testing.expect(t, g.history_limit == 0 && g.capacity == g.row_count, "the ring holds the screen only")
	g.scrolled, g.history_count = 30, 30 // the owner holds lines 0..29 as history
	row := grid.grid_get_row(&g, -1)
	if !testing.expect(t, row != nil, "history row -1 is made") do return
	testing.expect_value(t, row.cells[0].char, 'a' + rune(29 % 26))
	testing.expect_value(t, grid.grid_get_cell(&g, -30, 0).char, 'a')
	again := grid.grid_get_row(&g, -1)
	testing.expect(t, again == row && src.fetched == 2, "a made row is cached")
	testing.expect(t, grid.grid_get_row(&g, -31) == nil, "past the history is nothing")
	grid.grid_history_invalidate(&g)
	_ = grid.grid_get_row(&g, -1)
	testing.expect_value(t, src.fetched, 3)
	grid.grid_clear_history(&g)
	testing.expect(t, grid.grid_get_row(&g, -1) == nil, "cleared history is gone")
}

// Without a source nothing changes: history lives in the ring.
@(test)
test_grid_without_source_keeps_its_history :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.grid_init(&g, 4, 10, history = 8)
	defer grid.grid_destroy(&g)
	g.rows[grid.grid_physical_row(&g, 0)].cells[0].char = 'X'
	_ = grid.grid_scroll_up(&g, nil, 0, 3, 1)
	testing.expect_value(t, g.history_count, 1)
	testing.expect_value(t, grid.grid_get_cell(&g, -1, 0).char, 'X')
}
