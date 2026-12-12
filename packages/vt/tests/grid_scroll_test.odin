package terminal_tests

import "core:testing"
import cell "../cell"
import damage "../damage"
import grid "../grid"

// Rows 0..5 hold 'A'..'F' in every column; row 2 is wrapped, row 3 is a prompt.
@(private = "file")
_lettered_grid :: proc(g: ^grid.Grid, d: ^damage.Damage_Tracker) {
	grid.grid_init(g, 6, 4)
	damage.damage_init(d, 6, 4)
	for r in 0 ..< 6 {
		for c in 0 ..< 4 {
			_ = grid.grid_set_cell(g, nil, r, c, cell.cell_make(rune('A' + r), 1, 0, {}, {.Has_Direct_Color}), {fg = {9, 9, 9}, has_fg = true})
		}
	}
	grid.grid_get_row(g, 2).wrap = true
	grid.grid_get_row(g, 3).is_prompt = true
	_ = damage.damage_consume(d)
}

@(private = "file")
_row_letters :: proc(g: ^grid.Grid) -> (out: [6]rune) {
	for r in 0 ..< 6 do out[r] = grid.grid_get_cell(g, r, 3).char
	return
}

@test
test_region_scroll_up_rotates_rows :: proc(t: ^testing.T) {
	g: grid.Grid
	d: damage.Damage_Tracker
	_lettered_grid(&g, &d)
	defer grid.grid_destroy(&g)
	defer damage.damage_destroy(&d)

	testing.expect_value(t, grid.grid_scroll_up(&g, &d, 1, 4, 2), 2)
	testing.expect_value(t, _row_letters(&g), [6]rune{'A', 'D', 'E', ' ', ' ', 'F'})
	testing.expect(t, grid.grid_get_row(&g, 1).is_prompt, "prompt flag moves with its row")
	testing.expect(t, !grid.grid_get_row(&g, 3).wrap && !grid.grid_get_row(&g, 4).wrap, "vacated rows are reset")
	testing.expect_value(t, grid.grid_get_direct_color(&g, 1, 0).fg, [3]u8{9, 9, 9})
	testing.expect_value(t, grid.grid_get_direct_color(&g, 3, 0), cell.Direct_Color{})
	testing.expect_value(t, g.history_count, 0)

	j := damage.damage_consume(&d)
	testing.expect(t, !j.full_damage, "a region scroll damages only the region")
	testing.expect_value(t, j.min_row, 1)
	testing.expect_value(t, j.max_row, 4)
	testing.expect_value(t, j.full_rows, 4)
}

@test
test_region_scroll_down_rotates_rows :: proc(t: ^testing.T) {
	g: grid.Grid
	d: damage.Damage_Tracker
	_lettered_grid(&g, &d)
	defer grid.grid_destroy(&g)
	defer damage.damage_destroy(&d)

	testing.expect_value(t, grid.grid_scroll_down(&g, &d, 1, 4, 1), 1)
	testing.expect_value(t, _row_letters(&g), [6]rune{'A', ' ', 'B', 'C', 'D', 'F'})
	testing.expect(t, grid.grid_get_row(&g, 3).wrap, "wrap flag moves with its row")
	testing.expect(t, grid.grid_get_row(&g, 4).is_prompt, "prompt flag moves with its row")
	testing.expect(t, !grid.grid_get_row(&g, 1).is_prompt && !grid.grid_get_row(&g, 1).wrap, "vacated row is reset")
}

@test
test_region_scroll_whole_region_clears_it :: proc(t: ^testing.T) {
	g: grid.Grid
	d: damage.Damage_Tracker
	_lettered_grid(&g, &d)
	defer grid.grid_destroy(&g)
	defer damage.damage_destroy(&d)

	testing.expect_value(t, grid.grid_scroll_up(&g, &d, 1, 4, 9), 4)
	testing.expect_value(t, _row_letters(&g), [6]rune{'A', ' ', ' ', ' ', ' ', 'F'})
}

@test
test_full_scroll_resets_exposed_row :: proc(t: ^testing.T) {
	g: grid.Grid
	d: damage.Damage_Tracker
	_lettered_grid(&g, &d)
	defer grid.grid_destroy(&g)
	defer damage.damage_destroy(&d)

	testing.expect_value(t, grid.grid_scroll_up(&g, &d, 0, 5, 1), 1)
	testing.expect_value(t, _row_letters(&g), [6]rune{'B', 'C', 'D', 'E', 'F', ' '})
	testing.expect_value(t, grid.grid_get_direct_color(&g, 5, 2), cell.Direct_Color{})
	testing.expect_value(t, g.history_count, 1)
	testing.expect_value(t, grid.grid_get_cell(&g, -1, 0).char, 'A')
	testing.expect(t, damage.damage_consume(&d).full_damage, "a full scroll is whole-screen damage")
}

// Every region scroll, up and down, by every count, with the ring origin at
// every row of a grid that keeps history (so a region may cross the ring's
// end), moves rows exactly as a rotation of the region would.
@test
test_region_scroll_matches_a_rotation_everywhere :: proc(t: ^testing.T) {
	ROWS :: 6
	HISTORY :: 3
	g: grid.Grid
	grid.grid_init(&g, ROWS, 1, history = HISTORY)
	defer grid.grid_destroy(&g)
	for shift in 0 ..< ROWS + HISTORY {
		for top in 0 ..< ROWS - 1 {
			for bottom in top + 1 ..< ROWS {
				if top == 0 && bottom == ROWS - 1 do continue // the full-screen path moves the origin instead
				length := bottom - top + 1
				for n in 1 ..= length + 1 {
					for up in ([]bool{true, false}) {
						for r in 0 ..< ROWS do _ = grid.grid_set_cell(&g, nil, r, 0, cell.cell_make(rune('A' + r), 1, 0, {}, {}))
						before: [ROWS]rune
						for r in 0 ..< ROWS do before[r] = grid.grid_get_cell(&g, r, 0).char
						want := before
						moved := min(n, length)
						for k in 0 ..< length {
							src := k + moved if up else k - moved
							want[top + k] = before[top + src] if src >= 0 && src < length else ' '
						}
						if up do _ = grid.grid_scroll_up(&g, nil, top, bottom, n)
						else do _ = grid.grid_scroll_down(&g, nil, top, bottom, n)
						got: [ROWS]rune
						for r in 0 ..< ROWS do got[r] = grid.grid_get_cell(&g, r, 0).char
						if got != want {
							testing.expectf(t, false, "origin shift %d, rows %d..%d, n %d, up %v: got %v, want %v", shift, top, bottom, n, up, got, want)
							return
						}
					}
				}
			}
		}
		_ = grid.grid_scroll_up(&g, nil, 0, ROWS - 1, 1) // the next origin
	}
}

// grid_physical_row equals the modular index (origin + row) mod capacity, in
// [0, capacity), for every origin and for rows far outside the grid too.
@test
test_physical_row_is_the_modular_index :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.grid_init(&g, 3, 1, history = 2)
	defer grid.grid_destroy(&g)
	for origin in 0 ..< g.capacity {
		g.origin = origin
		for row in -3 * g.capacity ..= 3 * g.capacity {
			want := (origin + row) %% g.capacity
			got := grid.grid_physical_row(&g, row)
			if got != want {
				testing.expectf(t, false, "origin %d, row %d: got %d, want %d", origin, row, got, want)
				return
			}
		}
	}
}
