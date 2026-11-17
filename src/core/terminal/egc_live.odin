package core_terminal

// The EGC pool's owner side: when the pool is full, mark every cluster a cell
// still shows (screen, history, the other screen, surfaces) so the pool frees
// the rest.

import egc "egc"
import grid "grid"

@(private)
_terminal_egc_live :: proc(user: rawptr, live: []bool) {
	t := (^Terminal)(user)
	_grid_egc_live(&t.grid, live)
	_grid_egc_live(&t.alt_grid, live)
	for &s in t.surfaces do _grid_egc_live(&s.grid, live)
}

// _grid_egc_live marks the rows g holds; a grid whose history comes from a
// source holds only its screen and the history rows it made.
@(private = "file")
_grid_egc_live :: proc(g: ^grid.Grid, live: []bool) {
	from := 0 if g.source.fetch != nil else -g.history_count
	for r in from ..< g.row_count do _row_egc_live(grid.grid_get_row(g, r), live)
	for &row in grid.grid_history_cached(g) do _row_egc_live(&row, live)
}

@(private = "file")
_row_egc_live :: proc(row: ^grid.Row, live: []bool) {
	if row == nil do return
	for c in row.cells do if .Has_Egc in c.flags {
		i := int(c.char - egc.EGC_INDEX_BASE)
		if i >= 0 && i < len(live) do live[i] = true
	}
}
