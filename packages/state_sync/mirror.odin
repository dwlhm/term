package state_sync

// Screen_Mirror: a client's copy of the session, built only from frames. It
// keeps the visible rows of every grid plus history inside its budget; it never
// parses VT bytes and never reflows (D1).

import "core:mem"
import "core:strings"

Mirror_Grid :: struct {
	desc:          Grid_Desc,
	top_line:      Line,
	history_count: i64,
	rows, cols:    u16,
	visible:       [dynamic]Row, // rows top_line ..< top_line + rows
	history:       [dynamic]Row, // oldest first, inside the budget (D8)
	history_bytes: u64,
}

// Client_Seq: where a client stands in the frame stream; every client
// storage (this run mirror, a viewer's grid) decides with client_accept.
Client_Seq :: struct {
	seq:        Seq,   // the frame applied last; its FRAME_ACK is due
	epoch:      Epoch, // counts full replacements: +1 for every frame of a new core epoch or with base_seq 0
	core_epoch: Epoch, // the epoch of the core that sent the last frame
}

// client_accept: whether f applies, and whether it replaces everything held.
// A frame of a new core epoch or with base_seq 0 starts over; any other must
// follow the frame applied last, else .Stale_Frame. Accepting updates c.
client_accept :: proc(c: ^Client_Seq, f: ^Frame) -> (new_epoch: bool, err: Error) {
	new_epoch = f.base_seq == 0 || f.epoch != c.core_epoch
	if !new_epoch && f.base_seq != c.seq do return false, .Stale_Frame
	if new_epoch {
		c.epoch += 1
		c.core_epoch = f.epoch
	}
	c.seq = f.seq
	return new_epoch, .None
}

Screen_Mirror :: struct {
	using client: Client_Seq,
	grids:      [dynamic]Mirror_Grid,
	styles:     map[u16]Style,
	links:      map[u16]string,
	cursor:     Cursor,
	hints:      Ui_Hints,
	images:     map[u32]Image_Define,
	places:     map[u32]Placement,
	title:      string,
	budget:     History_Budget,
	allocator:  mem.Allocator,
}

// _ABSENT_LINE marks a visible slot the mirror holds no row for (a real line is
// scrolled + row >= 0).
@(private)
_ABSENT_LINE :: min(Line)

mirror_init :: proc(m: ^Screen_Mirror, budget: History_Budget, allocator := context.allocator) -> Error {
	if budget.min > budget.max do return .Bad_Budget
	m^ = {budget = budget, allocator = allocator}
	m.grids = make([dynamic]Mirror_Grid, 0, 1, allocator)
	m.styles = make(map[u16]Style, allocator)
	m.links = make(map[u16]string, allocator)
	m.images = make(map[u32]Image_Define, allocator)
	m.places = make(map[u32]Placement, allocator)
	return .None
}

mirror_destroy :: proc(m: ^Screen_Mirror) {
	for &g in m.grids {
		_drop_grid_rows(m, &g)
		_free_str(m, g.desc.title)
	}
	delete(m.grids)
	_free_links(m)
	delete(m.links)
	delete(m.styles)
	for _, &d in m.images do delete(d.frames, m.allocator)
	delete(m.images)
	delete(m.places)
	_free_str(m, m.title)
	_free_str(m, m.hints.pointer)
	m^ = {}
}

// mirror_row: the visible row `row` (0 = top) of a grid, ok = false outside it.
mirror_row :: proc(m: ^Screen_Mirror, grid: Grid_Id, row: int) -> (r: Row, ok: bool) {
	mg := mirror_grid(m, grid)
	if mg == nil || row < 0 || row >= len(mg.visible) do return {}, false
	r = mg.visible[row]
	if r.line == _ABSENT_LINE do return {}, false
	return r, true
}

// mirror_line: a row by line, visible or in history; ok = false when the
// mirror does not hold it (a HISTORY_REQ fetches it).
mirror_line :: proc(m: ^Screen_Mirror, grid: Grid_Id, line: Line) -> (r: Row, ok: bool) {
	mg := mirror_grid(m, grid)
	if mg == nil do return {}, false
	offset := line - mg.top_line
	if offset >= 0 && offset < i64(len(mg.visible)) {
		if at := mg.visible[int(offset)]; at.line == line do return at, true
	}
	if pos, found := _history_pos(mg.history[:], line); found do return mg.history[pos], true
	return {}, false
}

mirror_grid :: proc(m: ^Screen_Mirror, grid: Grid_Id) -> ^Mirror_Grid {
	for &g in m.grids do if g.desc.id == grid do return &g
	return nil
}

// mirror_set_budget applies a HISTORY_BUDGET change: history above max is
// dropped oldest first, below min is left for the core to backfill.
mirror_set_budget :: proc(m: ^Screen_Mirror, budget: History_Budget) -> Error {
	if budget.min > budget.max do return .Bad_Budget
	m.budget = budget
	for i in 0 ..< len(m.grids) do _trim_history(m, &m.grids[i])
	return .None
}

// _drop_grid_rows forgets everything one grid holds, keeping its descriptor.
@(private)
_drop_grid_rows :: proc(m: ^Screen_Mirror, g: ^Mirror_Grid) {
	for row in g.visible do _row_free(m, row)
	for row in g.history do _row_free(m, row)
	delete(g.visible)
	delete(g.history)
	g.visible, g.history = nil, nil
	g.top_line, g.history_count, g.rows, g.cols, g.history_bytes = 0, 0, 0, 0, 0
}

// _trim_history drops the oldest rows until the history fits m.budget.max.
@(private)
_trim_history :: proc(m: ^Screen_Mirror, g: ^Mirror_Grid) {
	if g.history_bytes <= m.budget.max do return
	drop := 0
	bytes := g.history_bytes
	for drop < len(g.history) && bytes > m.budget.max {
		bytes -= row_size(g.history[drop])
		drop += 1
	}
	for i in 0 ..< drop do _row_free(m, g.history[i])
	if drop < len(g.history) do copy(g.history[:], g.history[drop:])
	resize(&g.history, len(g.history) - drop)
	g.history_bytes = bytes
}

// _history_pos: where line belongs in the line-sorted history and whether it is
// already there.
@(private)
_history_pos :: proc(rows: []Row, line: Line) -> (pos: int, found: bool) {
	lo, hi := 0, len(rows)
	for lo < hi {
		mid := (lo + hi) / 2
		if rows[mid].line < line do lo = mid + 1
		else do hi = mid
	}
	return lo, lo < len(rows) && rows[lo].line == line
}

// _clone_row copies a frame row into the mirror's allocator.
@(private)
_clone_row :: proc(m: ^Screen_Mirror, src: Row) -> Row {
	runs := make([]Run, len(src.runs), m.allocator)
	for run, i in src.runs {
		runs[i] = run
		runs[i].text = _clone_str(m, run.text)
	}
	return {line = src.line, gen = src.gen, flags = src.flags, runs = runs}
}

@(private)
_row_free :: proc(m: ^Screen_Mirror, r: Row) {
	for run in r.runs do _free_str(m, run.text)
	delete(r.runs, m.allocator)
}

@(private)
_clone_str :: proc(m: ^Screen_Mirror, s: string) -> string {
	return strings.clone(s, m.allocator)
}

@(private)
_free_str :: proc(m: ^Screen_Mirror, s: string) {
	if len(s) == 0 do return
	delete(s, m.allocator)
}

// _free_links forgets every URI of the current epoch.
@(private)
_free_links :: proc(m: ^Screen_Mirror) {
	for _, uri in m.links do _free_str(m, uri)
	clear(&m.links)
}
