package state_sync_tests

// A mirror holds no more than a core can describe: the main grid plus at most
// MAX_SURFACES surfaces whose cells fit MAX_SURFACE_CELL_BUDGET together. A
// frame describing more is refused whole, like a stale one, so a few bytes on
// the wire never make the mirror allocate gigabytes.

import "core:testing"
import ss ".."
import terminal "../../../src/core/terminal"

@(private = "file")
_mirror :: proc(t: ^testing.T) -> (m: ss.Screen_Mirror, ok: bool) {
	err := ss.mirror_init(&m, ss.History_Budget{0, ss.DEFAULT_HISTORY_MAX})
	return m, testing.expect_value(t, err, ss.Error.None)
}

@(test)
test_mirror_bounds_match_the_core :: proc(t: ^testing.T) {
	testing.expect_value(t, ss.MIRROR_MAX_GRIDS, 1 + terminal.MAX_SURFACES)
	testing.expect_value(t, ss.MIRROR_SURFACE_CELLS, terminal.MAX_SURFACE_CELL_BUDGET)
}

@(test)
test_mirror_refuses_more_grids_than_a_core_makes :: proc(t: ^testing.T) {
	m, ok := _mirror(t)
	if !ok do return
	defer ss.mirror_destroy(&m)
	views := make([]ss.Grid_View, ss.MIRROR_MAX_GRIDS + 1, context.temp_allocator)
	for &v, i in views do v = {grid = ss.Grid_Id(i), rows = 1, cols = 1}
	f := ss.Frame{seq = 1, epoch = 1, views = views}
	testing.expect_value(t, ss.mirror_apply(&m, &f), ss.Error.Too_Big)
	testing.expect_value(t, len(m.grids), 0)
	testing.expect_value(t, m.seq, ss.Seq(0))

	f.views = views[:ss.MIRROR_MAX_GRIDS]
	testing.expect_value(t, ss.mirror_apply(&m, &f), ss.Error.None)
	testing.expect_value(t, len(m.grids), ss.MIRROR_MAX_GRIDS)
}

@(test)
test_mirror_refuses_grids_piled_up_over_frames :: proc(t: ^testing.T) {
	m, ok := _mirror(t)
	if !ok do return
	defer ss.mirror_destroy(&m)
	half := ss.MIRROR_MAX_GRIDS / 2 + 1
	first := make([]ss.Grid_View, half, context.temp_allocator)
	second := make([]ss.Grid_View, half, context.temp_allocator)
	for i in 0 ..< half {
		first[i] = {grid = ss.Grid_Id(i), rows = 1, cols = 1}
		second[i] = {grid = ss.Grid_Id(half + i), rows = 1, cols = 1}
	}
	f1 := ss.Frame{seq = 1, epoch = 1, views = first}
	testing.expect_value(t, ss.mirror_apply(&m, &f1), ss.Error.None)
	f2 := ss.Frame{seq = 2, base_seq = 1, epoch = 1, views = second}
	testing.expect_value(t, ss.mirror_apply(&m, &f2), ss.Error.Too_Big)
	testing.expect_value(t, len(m.grids), half)
	testing.expect_value(t, m.seq, ss.Seq(1))
}

@(test)
test_mirror_refuses_surfaces_over_the_cell_budget :: proc(t: ^testing.T) {
	m, ok := _mirror(t)
	if !ok do return
	defer ss.mirror_destroy(&m)
	// the main grid may be as tall as a resize says; surfaces share one budget
	main := ss.Grid_View{grid = 0, rows = max(u16), cols = 1}
	fits := []ss.Grid_View{main, {grid = 1, rows = 1024, cols = 512}, {grid = 2, rows = 1024, cols = 512}}
	f := ss.Frame{seq = 1, epoch = 1, views = fits}
	testing.expect_value(t, ss.mirror_apply(&m, &f), ss.Error.None)

	over := []ss.Grid_View{{grid = 3, rows = 1, cols = 1}}
	g := ss.Frame{seq = 2, base_seq = 1, epoch = 1, views = over}
	testing.expect_value(t, ss.mirror_apply(&m, &g), ss.Error.Too_Big)

	// a surface without columns still holds its rows: 17 × 65535 rows is over
	many := make([]ss.Grid_View, 17, context.temp_allocator)
	for &v, i in many do v = {grid = ss.Grid_Id(100 + i), rows = max(u16), cols = 0}
	k := ss.Frame{seq = 100, epoch = 100, views = many}
	testing.expect_value(t, ss.mirror_apply(&m, &k), ss.Error.Too_Big)
}
