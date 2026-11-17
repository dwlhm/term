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

@(private = "file")
_grid_egc_live :: proc(g: ^grid.Grid, live: []bool) {
	for r in -g.history_count ..< g.row_count {
		row := grid.grid_get_row(g, r)
		if row == nil do continue
		for c in row.cells do if .Has_Egc in c.flags {
			i := int(c.char - egc.EGC_INDEX_BASE)
			if i >= 0 && i < len(live) do live[i] = true
		}
	}
}
