package terminal_grid

import "core:slice"
import "base:runtime"
import cell "../cell"
import damage "../damage"

Row :: struct {
	cells:         []cell.Semantic_Cell,
	direct_colors: []cell.Direct_Color,
	generation:    u32,
	occ:           u16, // cells at [occ:] are CELL_DEFAULT with no colour (an upper bound)
	is_prompt:     bool,
	wrap:          bool,
}

Grid_Retire_Proc :: proc(user_data: rawptr, row: ^Row, line: i64)

DEFAULT_SCROLLBACK :: 2048
GRID_BLOCK_ROWS    :: 64
GRID_MAX_COLS      :: int(max(u16)) // Row.occ is a u16: keeps Row at 40 bytes for region scrolls

Grid :: struct {
	rows:          []Row,
	cell_blocks:   [][]cell.Semantic_Cell,
	color_blocks:  [][]cell.Direct_Color,
	row_count:     int,
	col_count:     int,
	capacity:      int,
	origin:        int,
	history_count: int,
	history_limit: int, // 0 for the alternate screen: scrolling never becomes scrollback
	scrolled:      i64, // rows ever scrolled off the top: line = scrolled + row names a row across scrolls
	scroll_generation: u32, // origin changes that keep scrolled and logical line numbers fixed
	// layout_gen grows whenever lines stop naming the same content (reflow,
	// history cleared): a (line, gen) seen before it means nothing after it.
	layout_gen:    u32,
	source:        History_Source,  // set: history comes from its owner (grid_history_source.odin)
	cache:         ^_History_Cache, // history rows made from source
	on_retire:     Grid_Retire_Proc,
	user_data:     rawptr,
	allocator:     runtime.Allocator,
}

grid_physical_row :: proc(g: ^Grid, logical_row: int) -> int {
	if g == nil || g.capacity == 0 do return 0
	// origin is in [0, capacity) and a row in range is within capacity of it
	// (history rows are negative), so one compare does what a division would;
	// anything further out still takes the division.
	idx := g.origin + logical_row
	if idx >= g.capacity {
		idx -= g.capacity
		if idx >= g.capacity do idx %= g.capacity
	} else if idx < 0 {
		idx += g.capacity
		if idx < 0 do idx %%= g.capacity
	}
	return idx
}

grid_init :: proc(
	g: ^Grid,
	rows, cols: int,
	allocator: runtime.Allocator = context.allocator,
	history: int = DEFAULT_SCROLLBACK,
) {
	if g == nil do return
	g.row_count = max(1, rows)
	g.col_count = clamp(cols, 1, GRID_MAX_COLS)
	g.history_limit = max(0, history)
	g.capacity = g.row_count + g.history_limit
	g.origin = 0
	g.history_count = 0
	g.allocator = allocator

	block_count := (g.capacity + GRID_BLOCK_ROWS - 1) / GRID_BLOCK_ROWS
	g.cell_blocks = make([][]cell.Semantic_Cell, block_count, allocator)
	g.color_blocks = make([][]cell.Direct_Color, block_count, allocator)
	g.rows = make([]Row, g.capacity, allocator)
	for i in 0..<g.row_count {
		grid_ensure_row(g, i)
	}
}

grid_ensure_row :: proc(g: ^Grid, phys: int) {
	block_index := phys / GRID_BLOCK_ROWS
	if len(g.cell_blocks[block_index]) > 0 do return

	first := block_index * GRID_BLOCK_ROWS
	end := min(first + GRID_BLOCK_ROWS, g.capacity)
	count := end - first
	g.cell_blocks[block_index] = make([]cell.Semantic_Cell, count * g.col_count, g.allocator)
	g.color_blocks[block_index] = make([]cell.Direct_Color, count * g.col_count, g.allocator)
	_fill_cells(g.cell_blocks[block_index], g.color_blocks[block_index], cell.CELL_DEFAULT, {})
	for row in first..<end {
		offset := (row - first) * g.col_count
		g.rows[row] = Row{
			cells         = g.cell_blocks[block_index][offset : offset + g.col_count],
			direct_colors = g.color_blocks[block_index][offset : offset + g.col_count],
			generation    = 1,
		}
	}
}

grid_destroy :: proc(g: ^Grid) {
	if g == nil do return
	_history_cache_free(g)
	g.source = {}
	for block in g.cell_blocks {
		if len(block) > 0 do delete(block, g.allocator)
	}
	for block in g.color_blocks {
		if len(block) > 0 do delete(block, g.allocator)
	}
	if len(g.cell_blocks) > 0 {
		delete(g.cell_blocks, g.allocator)
		g.cell_blocks = nil
	}
	if len(g.color_blocks) > 0 {
		delete(g.color_blocks, g.allocator)
		g.color_blocks = nil
	}
	if len(g.rows) > 0 {
		delete(g.rows, g.allocator)
		g.rows = nil
	}
	g.row_count = 0
	g.col_count = 0
	g.capacity = 0
	g.origin = 0
	g.history_count = 0
	g.history_limit = 0
}

grid_get_row :: proc(g: ^Grid, row: int) -> ^Row {
	if g == nil || row < -g.history_count || row >= g.row_count do return nil
	if row < 0 && g.source.fetch != nil do return _history_row(g, row)
	phys := grid_physical_row(g, row)
	if phys < 0 || phys >= len(g.rows) do return nil
	#no_bounds_check return &g.rows[phys] // checked on the line above
}

grid_get_cell :: proc(g: ^Grid, row, col: int) -> cell.Semantic_Cell {
	if g == nil || row < -g.history_count || row >= g.row_count || col < 0 || col >= g.col_count {
		return cell.CELL_DEFAULT
	}
	return grid_get_row(g, row).cells[col]
}

grid_get_direct_color :: proc(g: ^Grid, row, col: int) -> cell.Direct_Color {
	if g == nil || row < -g.history_count || row >= g.row_count || col < 0 || col >= g.col_count {
		return {}
	}
	return grid_get_row(g, row).direct_colors[col]
}

grid_get_cell_ptr :: proc(g: ^Grid, row, col: int) -> ^cell.Semantic_Cell {
	if g == nil || row < 0 || row >= g.row_count || col < 0 || col >= g.col_count {
		return nil
	}
	phys := grid_physical_row(g, row)
	return &g.rows[phys].cells[col]
}

grid_set_cell :: proc(g: ^Grid, d: ^damage.Damage_Tracker, row, col: int, c: cell.Semantic_Cell, dc: cell.Direct_Color = {}) -> bool {
	if g == nil || row < 0 || row >= g.row_count || col < 0 || col >= g.col_count {
		return false
	}
	phys := grid_physical_row(g, row)
	r := &g.rows[phys]
	tracks_decoration := .Has_Direct_Color in c.flags || .Has_Hyperlink in c.flags || .Has_Underline_Decor in c.flags
	if r.cells[col] != c || (tracks_decoration && r.direct_colors[col] != dc) {
		r.cells[col] = c
		if tracks_decoration {
			r.direct_colors[col] = dc
		} else {
			r.direct_colors[col] = {}
		}
		r.generation += 1
		r.occ = max(r.occ, u16(col + 1))
		if d != nil {
			damage.damage_mark_cell(d, row, col, r.generation)
		}
	}
	return true
}

grid_clear_line :: proc(
	g: ^Grid,
	d: ^damage.Damage_Tracker,
	row: int,
	col_start: int = 0,
	col_end: int = -1,
	fill: cell.Semantic_Cell = cell.CELL_DEFAULT,
	dc: cell.Direct_Color = {},
) {
	if g == nil || row < 0 || row >= g.row_count do return
	phys := grid_physical_row(g, row)
	r := &g.rows[phys]

	c_end := g.col_count if col_end < 0 else min(g.col_count, col_end)
	c_start := max(0, col_start)
	if c_start >= c_end do return

	// Boundary wide-char sanitization
	blank := fill == cell.CELL_DEFAULT && dc == {}
	if c_start > 0 && .Wide_Continuation in r.cells[c_start].flags {
		r.cells[c_start - 1] = fill
		r.direct_colors[c_start - 1] = dc
	}
	if c_end < g.col_count && .Wide_Continuation in r.cells[c_end].flags {
		r.cells[c_end] = fill
		r.direct_colors[c_end] = dc
		if !blank do r.occ = max(r.occ, u16(c_end + 1))
	}

	if blank {
		// Cells at [occ:] are already blank: only the written part is cleared.
		e := max(c_start, min(c_end, int(r.occ)))
		_fill_cells(r.cells[c_start:e], r.direct_colors[c_start:e], fill, dc)
		if c_end >= int(r.occ) do r.occ = min(r.occ, u16(c_start))
	} else {
		_fill_cells(r.cells[c_start:c_end], r.direct_colors[c_start:c_end], fill, dc)
		r.occ = max(r.occ, u16(c_end))
	}
	if c_start == 0 && c_end >= g.col_count {
		r.wrap = false
		r.is_prompt = false
	}
	r.generation += 1
	if d != nil {
		damage.damage_mark_span(d, row, c_start, c_end, r.generation)
	}
}

grid_clear_all :: proc(
	g: ^Grid,
	d: ^damage.Damage_Tracker,
	fill: cell.Semantic_Cell = cell.CELL_DEFAULT,
	dc: cell.Direct_Color = {},
) {
	if g == nil do return
	for r in 0..<g.row_count {
		grid_clear_line(g, d, r, 0, g.col_count, fill, dc)
	}
	if d != nil {
		damage.damage_mark_all(d, 1)
	}
}

grid_clear_history :: proc(g: ^Grid) {
	if g == nil do return
	g.history_count = 0
	g.layout_gen += 1
	grid_history_invalidate(g)
}

// grid_history_prepend makes room for one line older than the oldest history
// row and returns it, cleared (a viewer filling history it is sent newest
// first); nil once the history is full.
grid_history_prepend :: proc(g: ^Grid) -> ^Row {
	if g == nil || g.history_count >= g.history_limit do return nil
	phys := grid_physical_row(g, -(g.history_count + 1))
	grid_ensure_row(g, phys)
	g.history_count += 1
	r := &g.rows[phys]
	_row_reset(r, cell.CELL_DEFAULT, {})
	return r
}

// grid_row_reset clears a whole row (cells, colours, wrap and prompt flags).
grid_row_reset :: proc(r: ^Row) {
	if r != nil do _row_reset(r, cell.CELL_DEFAULT, {})
}

// grid_scroll_up scrolls content up by n rows.
// If scrolling the entire grid (0 to row_count-1), it executes in O(1) via ring buffer origin shift.
grid_scroll_up :: proc(
	g: ^Grid,
	d: ^damage.Damage_Tracker,
	top, bottom: int,
	n: int,
	fill: cell.Semantic_Cell = cell.CELL_DEFAULT,
	dc: cell.Direct_Color = {},
) -> int {
	if g == nil || g.row_count == 0 || n <= 0 do return 0
	t := max(0, top)
	b := min(g.row_count - 1, bottom)
	if t >= b do return 0

	actual := min(n, b - t + 1)

	// O(1) fast path: full-screen scroll
	if t == 0 && b == g.row_count - 1 {
		if g.on_retire != nil {
			for i in 0..<actual {
				phys := grid_physical_row(g, i)
				g.on_retire(g.user_data, &g.rows[phys], g.scrolled + i64(i))
			}
		}
		g.origin = (g.origin + actual) % g.capacity
		g.history_count = min(g.history_count + actual, g.history_limit)
		g.scrolled += i64(actual)
		// Clear bottom exposed rows
		for i in 0..<actual {
			lr := g.row_count - actual + i
			phys := grid_physical_row(g, lr)
			grid_ensure_row(g, phys)
			_row_reset(&g.rows[phys], fill, dc)
		}
		if d != nil {
			damage.damage_mark_all(d, 1)
		}
		return actual
	}

	// Sub-region scroll (DECSTBM margins): rotate the Row headers (slices into
	// the pools) inside [t, b]; no cell data moves. The vacated rows end up at
	// the bottom of the region and are reset.
	length := b - t + 1
	base := grid_physical_row(g, t)
	_rotate_rows(g, base, length, actual)
	_reset_rows(g, base, length - actual, actual, fill, dc)
	_mark_region(g, d, t, b)

	return actual
}

// grid_scroll_down scrolls content down by n rows.
grid_scroll_down :: proc(
	g: ^Grid,
	d: ^damage.Damage_Tracker,
	top, bottom: int,
	n: int,
	fill: cell.Semantic_Cell = cell.CELL_DEFAULT,
	dc: cell.Direct_Color = {},
) -> int {
	if g == nil || g.row_count == 0 || n <= 0 do return 0
	t := max(0, top)
	b := min(g.row_count - 1, bottom)
	if t >= b do return 0

	actual := min(n, b - t + 1)

	// Moving the origin back would overwrite history with rows dropped
	// from the bottom. Only use this path while history is empty.
	if t == 0 && b == g.row_count - 1 && g.history_count == 0 {
		g.origin -= actual
		if g.origin < 0 do g.origin += g.capacity
		g.scroll_generation += 1
		for i in 0..<actual {
			phys := grid_physical_row(g, i)
			grid_ensure_row(g, phys)
			_row_reset(&g.rows[phys], fill, dc)
		}
		if d != nil do damage.damage_mark_all(d, 1)
		return actual
	}

	length := b - t + 1
	base := grid_physical_row(g, t)
	_rotate_rows(g, base, length, (length - actual) % length)
	_reset_rows(g, base, 0, actual, fill, dc)
	_mark_region(g, d, t, b)

	return actual
}

grid_resize :: proc(
	g: ^Grid,
	d: ^damage.Damage_Tracker,
	new_rows, new_cols: int,
	cursor_row: ^int = nil,
	cursor_col: ^int = nil,
	cursor_pending_wrap: ^bool = nil,
	displacement: ^int = nil,
) {
	grid_resize_reflow(g, d, new_rows, new_cols, cursor_row, cursor_col, cursor_pending_wrap, displacement)
	g.layout_gen += 1
}

// _ring_step: the physical index k rows after physical index p, for
// 0 <= k < capacity: one compare instead of a division per row.
@(private = "file")
_ring_step :: #force_inline proc(g: ^Grid, p, k: int) -> int {
	q := p + k
	return q - g.capacity if q >= g.capacity else q
}

// _rotate_rows rotates the length Row headers that start at physical row
// base up by shift (the header shift rows down lands first), moving each
// header once: one cycle per gcd(length, shift). shift 0 or length moves
// nothing.
@(private = "file")
_rotate_rows :: proc(g: ^Grid, base, length, shift: int) #no_bounds_check {
	if shift <= 0 || shift >= length do return
	// _ring_step stays in [0, capacity): the one check that covers every index.
	if g.capacity != len(g.rows) || base < 0 || base >= g.capacity || length > g.capacity do return
	cycles := length
	for r := shift; r != 0; cycles, r = r, cycles % r {}
	for c in 0 ..< cycles {
		held := g.rows[_ring_step(g, base, c)]
		i := c
		for {
			j := i + shift
			if j >= length do j -= length
			if j == c do break
			dst := &g.rows[_ring_step(g, base, i)]
			// State sync versions logical lines. Keep the destination's
			// generation until _mark_region advances it after the rotation.
			gen := dst.generation
			dst^ = g.rows[_ring_step(g, base, j)]
			dst.generation = gen
			i = j
		}
		dst := &g.rows[_ring_step(g, base, i)]
		held.generation = dst.generation
		dst^ = held
	}
}

// _reset_rows resets count rows from offset first of the run that starts at
// physical row base.
@(private = "file")
_reset_rows :: proc(g: ^Grid, base, first, count: int, fill: cell.Semantic_Cell, dc: cell.Direct_Color) #no_bounds_check {
	if g.capacity != len(g.rows) || base < 0 || base >= g.capacity || first < 0 || first + count > g.capacity do return
	for k in first ..< first + count do _row_reset(&g.rows[_ring_step(g, base, k)], fill, dc)
}

// _row_reset clears a whole row to `fill`, including its line flags. A blank
// fill only touches the cells written since the last reset (`occ`).
@(private = "file")
_row_reset :: #force_inline proc(r: ^Row, fill: cell.Semantic_Cell, dc: cell.Direct_Color) {
	if fill == cell.CELL_DEFAULT && dc == {} {
		_fill_cells(r.cells[:r.occ], r.direct_colors[:r.occ], fill, dc)
		r.occ = 0
	} else {
		_fill_cells(r.cells, r.direct_colors, fill, dc)
		r.occ = u16(len(r.cells))
	}
	r.generation += 1
	r.wrap = false
	r.is_prompt = false
}

// _fill_cells writes each array in its own pass; the common all-default
// colour is a memset. Cells are stored as u64 words: that loop vectorizes
// (the 4-aligned struct loop does not), and slice.fill's doubling memmoves
// cost more than the stores on the short rows most resets clear.
@(private = "file")
_fill_cells :: #force_inline proc(cells: []cell.Semantic_Cell, colors: []cell.Direct_Color, fill: cell.Semantic_Cell, dc: cell.Direct_Color) {
	#assert(size_of(cell.Semantic_Cell) == size_of(u64))
	word := transmute(u64)fill
	for &w in slice.reinterpret([]u64, cells) do w = word
	if dc == {} {
		slice.zero(colors)
	} else {
		for &c in colors do c = dc
	}
}

// _mark_region bumps the generation of every row in [t, b] and marks it dirty.
@(private = "file")
_mark_region :: proc(g: ^Grid, d: ^damage.Damage_Tracker, t, b: int) #no_bounds_check {
	if g.capacity != len(g.rows) || b - t >= g.capacity do return // _ring_step keeps p in [0, capacity)
	p := grid_physical_row(g, t)
	for i in t..=b {
		r := &g.rows[p]
		r.generation += 1
		if d != nil do damage.damage_mark_row(d, i, r.generation)
		p = _ring_step(g, p, 1)
	}
}
