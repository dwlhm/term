package terminal_grid

// History a grid does not hold (a state-sync viewer keeps its history
// encoded, SS20): with a source, the ring holds the visible rows only
// (history_limit 0), history_count is the source owner's to keep, and a
// history row is made on demand into a small cache of rows. Pointers to a
// cached row stay valid until HISTORY_CACHE_ROWS other history rows were read.

import "core:mem"
import cell "../cell"

History_Source :: struct {
	// fetch fills dst (cleared, col_count wide) with history line `line`;
	// false = the owner does not have it (dst stays blank).
	fetch: proc(user: rawptr, line: i64, dst: ^Row) -> bool,
	user:  rawptr,
}

// HISTORY_CACHE_ROWS: history rows kept made; at least a screenful, so a
// view scrolled into history renders from the cache.
HISTORY_CACHE_ROWS :: 64

@(private)
_History_Cache :: struct {
	rows:  [HISTORY_CACHE_ROWS]Row,
	lines: [HISTORY_CACHE_ROWS]i64,
	next:  int,
}

@(private)
_NO_LINE :: min(i64)

// grid_set_history_source gives g's history to src; g must hold no history
// yet. The ring shrinks to the screen: scrolling never fills rows of its own.
grid_set_history_source :: proc(g: ^Grid, src: History_Source) {
	if g == nil do return
	if g.capacity != g.row_count {
		rows, cols, alloc, scrolled, layout := g.row_count, g.col_count, g.allocator, g.scrolled, g.layout_gen
		grid_destroy(g)
		grid_init(g, rows, cols, alloc, 0)
		g.scrolled, g.layout_gen = scrolled, layout + 1
	}
	g.source = src
	g.history_limit, g.history_count = 0, 0
	if g.cache == nil do g.cache = new(_History_Cache, g.allocator)
	grid_history_invalidate(g)
}

// grid_history_invalidate forgets the made rows (the owner changed lines).
grid_history_invalidate :: proc(g: ^Grid) {
	if g == nil || g.cache == nil do return
	for &l in g.cache.lines do l = _NO_LINE
}

// grid_history_cached: the made history rows (a sweep of clusters marks them live).
grid_history_cached :: proc(g: ^Grid) -> []Row {
	if g == nil || g.cache == nil do return nil
	return g.cache.rows[:]
}

@(private)
_history_row :: proc(g: ^Grid, row: int) -> ^Row {
	line := g.scrolled + i64(row)
	c := g.cache
	for l, i in c.lines do if l == line do return &c.rows[i]
	i := c.next
	c.next = (c.next + 1) % HISTORY_CACHE_ROWS
	r := &c.rows[i]
	if len(r.cells) != g.col_count do _cache_row_fit(g, r)
	grid_row_reset(r)
	c.lines[i] = line
	if !g.source.fetch(g.source.user, line, r) do grid_row_reset(r)
	return r
}

@(private = "file")
_cache_row_fit :: proc(g: ^Grid, r: ^Row) {
	if len(r.cells) > 0 {
		delete(r.cells, g.allocator)
		delete(r.direct_colors, g.allocator)
	}
	r^ = {cells = make([]cell.Semantic_Cell, g.col_count, g.allocator), direct_colors = make([]cell.Direct_Color, g.col_count, g.allocator)}
	for &c in r.cells do c = cell.CELL_DEFAULT // occ 0 says every cell is blank: make it so
}

@(private)
_history_cache_free :: proc(g: ^Grid) {
	if g.cache == nil do return
	for &r in g.cache.rows do if len(r.cells) > 0 {
		delete(r.cells, g.allocator)
		delete(r.direct_colors, g.allocator)
	}
	mem.free(g.cache, g.allocator)
	g.cache = nil
}
