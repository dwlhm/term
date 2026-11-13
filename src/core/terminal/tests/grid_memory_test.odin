package terminal_tests

import "core:mem"
import "core:testing"
import cell "../cell"
import grid "../grid"

@(private = "file")
_allocated_blocks :: proc(g: ^grid.Grid) -> int {
	count := 0
	for block in g.cell_blocks {
		if len(block) > 0 do count += 1
	}
	return count
}

@test
test_grid_capacity_matches_rows_and_history :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.grid_init(&g, 42, 8, context.allocator, 2048)
	defer grid.grid_destroy(&g)
	testing.expect_value(t, g.capacity, 42 + 2048)
	testing.expect_value(t, g.history_limit, 2048)

	alt: grid.Grid
	grid.grid_init(&alt, 42, 8, context.allocator, 0)
	defer grid.grid_destroy(&alt)
	testing.expect_value(t, alt.capacity, 42)
	testing.expect_value(t, alt.history_limit, 0)
}

@test
test_grid_blocks_allocate_on_first_exposure :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.grid_init(&g, 42, 4, context.allocator, 2048)
	defer grid.grid_destroy(&g)
	testing.expect_value(t, _allocated_blocks(&g), 1)

	for _ in 0 ..< 100 {
		_ = grid.grid_scroll_up(&g, nil, 0, g.row_count - 1, 1)
	}
	testing.expect_value(t, g.history_count, 100)
	testing.expect_value(t, _allocated_blocks(&g), (42 + 100 + grid.GRID_BLOCK_ROWS - 1) / grid.GRID_BLOCK_ROWS)
}

@test
test_grid_history_wrap_keeps_oldest_content :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.grid_init(&g, 5, 4, context.allocator, 10)
	defer grid.grid_destroy(&g)

	for i in 0 ..< 1000 {
		value := cell.CELL_DEFAULT
		value.char = rune(0x1000 + i)
		_ = grid.grid_set_cell(&g, nil, g.row_count - 1, 0, value)
		_ = grid.grid_scroll_up(&g, nil, 0, g.row_count - 1, 1)
	}
	testing.expect_value(t, g.history_count, 10)
	testing.expect_value(t, grid.grid_get_cell(&g, -g.history_count, 0).char, rune(0x1000 + 1000 - 10 - (5 - 1)))
	testing.expect_value(t, _allocated_blocks(&g), len(g.cell_blocks))
}

@test
test_grid_row_pointer_survives_scrolling :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.grid_init(&g, 8, 4, context.allocator, 64)
	defer grid.grid_destroy(&g)
	held := grid.grid_get_row(&g, 0)

	for _ in 0 ..< 200 {
		_ = grid.grid_scroll_up(&g, nil, 0, g.row_count - 1, 1)
	}
	testing.expect_value(t, len(held.cells), g.col_count)
	testing.expect_value(t, len(held.direct_colors), g.col_count)
}

@test
test_grid_destroy_partial_blocks_releases_all_memory :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)

	g: grid.Grid
	grid.grid_init(&g, 42, 4, allocator, 2048)
	for _ in 0 ..< 100 {
		_ = grid.grid_scroll_up(&g, nil, 0, g.row_count - 1, 1)
	}
	grid.grid_destroy(&g)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, 0)
}

// A full-screen scroll down must not move the history window: every history
// row keeps its storage and content (the origin shortcut only runs without history).
@test
test_grid_scroll_down_keeps_history :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.grid_init(&g, 4, 2, context.allocator, 200)
	defer grid.grid_destroy(&g)

	for i in 0 ..< 10 {
		value := cell.CELL_DEFAULT
		value.char = rune('a' + i)
		_ = grid.grid_set_cell(&g, nil, 0, 0, value)
		_ = grid.grid_scroll_up(&g, nil, 0, g.row_count - 1, 1)
	}
	_ = grid.grid_scroll_down(&g, nil, 0, g.row_count - 1, 3)
	testing.expect_value(t, g.history_count, 10)
	for r in -g.history_count ..< 0 {
		row := grid.grid_get_row(&g, r)
		testing.expect_value(t, len(row.cells), g.col_count)
		testing.expect_value(t, row.cells[0].char, rune('a' + r + 10))
	}
}
