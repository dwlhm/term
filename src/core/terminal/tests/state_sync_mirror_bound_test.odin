package terminal_tests

// A state_sync mirror holds no more than a core can describe: the main grid
// plus at most MAX_SURFACES surfaces whose cells fit MAX_SURFACE_CELL_BUDGET
// together. The mirror keeps its own copies of the bounds (packages/** must
// not import src/**, src/tests/layer_boundary_test.odin); this test, on the
// side that sees both, keeps them equal.

import "core:testing"
import ss "../../../../packages/state_sync"
import terminal "../"

@(test)
test_mirror_bounds_match_the_core :: proc(t: ^testing.T) {
	testing.expect_value(t, ss.MIRROR_MAX_GRIDS, 1 + terminal.MAX_SURFACES)
	testing.expect_value(t, ss.MIRROR_SURFACE_CELLS, terminal.MAX_SURFACE_CELL_BUDGET)
}
