package state_sync

// Screen_Mirror: a client's copy of the session, built only from frames. It
// keeps the visible rows of every grid plus history inside its budget; it never
// parses VT bytes and never reflows (D1).

import "core:mem"

Mirror_Grid :: struct {
	desc:          Grid_Desc,
	top_line:      Line,
	history_count: i64,
	rows, cols:    u16,
	visible:       [dynamic]Row, // rows top_line ..< top_line + rows
	history:       [dynamic]Row, // oldest first, inside the budget (D8)
	history_bytes: u64,
}

Screen_Mirror :: struct {
	seq:       Seq, // the frame applied last; its FRAME_ACK is due
	epoch:     Epoch,
	grids:     [dynamic]Mirror_Grid,
	styles:    map[u16]Style,
	links:     map[u16]string,
	cursor:    Cursor,
	hints:     Ui_Hints,
	images:    map[u32]Image_Define,
	places:    map[u32]Placement,
	title:     string,
	budget:    History_Budget,
	allocator: mem.Allocator,
}

mirror_init :: proc(m: ^Screen_Mirror, budget: History_Budget, allocator := context.allocator) -> Error {
	return .Not_Implemented
}

mirror_destroy :: proc(m: ^Screen_Mirror) {
}

// mirror_apply takes the mirror to f's state. It copies what it keeps, so f's
// memory may be freed afterwards. .Stale_Frame when f.base_seq is newer than
// the mirror's state (a frame was lost and no epoch followed). Events go to
// out_events in arrival order; Unknown_Event never reaches it (D12).
mirror_apply :: proc(m: ^Screen_Mirror, f: ^Frame, out_events: ^[dynamic]Event = nil) -> Error {
	return .Not_Implemented
}

// mirror_row: the visible row `row` (0 = top) of a grid, ok = false outside it.
mirror_row :: proc(m: ^Screen_Mirror, grid: Grid_Id, row: int) -> (r: Row, ok: bool) {
	return {}, false
}

// mirror_line: a row by line, visible or in history; ok = false when the
// mirror does not hold it (a HISTORY_REQ fetches it).
mirror_line :: proc(m: ^Screen_Mirror, grid: Grid_Id, line: Line) -> (r: Row, ok: bool) {
	return {}, false
}

mirror_grid :: proc(m: ^Screen_Mirror, grid: Grid_Id) -> ^Mirror_Grid {
	return nil
}

// mirror_set_budget applies a HISTORY_BUDGET change: history above max is
// dropped oldest first, below min is left for the core to backfill.
mirror_set_budget :: proc(m: ^Screen_Mirror, budget: History_Budget) -> Error {
	return .Not_Implemented
}
