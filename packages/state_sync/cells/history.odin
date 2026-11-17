package state_sync_cells

// The viewer's lines of grid 0 as frames brought them (SS20): screen and
// history alike, keyed by line, runs and text in one block per line. The
// grid holds only the screen as cells; a history row is made from here when
// it is read (grid.History_Source). History (these lines and the rows made
// from them) stays within the history budget (D8); the oldest goes first. A
// new epoch empties it, like the core's tables.

import "base:runtime"
import "core:slice"
import ss ".."
import grid "../../../src/core/terminal/grid"
import cell "../../../src/core/terminal/cell"

History_Store :: struct {
	lines:     [dynamic]Stored_Line, // ascending line
	bytes:     int,
	limit:     int,
	allocator: runtime.Allocator,
}

Stored_Line :: struct {
	line:  ss.Line,
	flags: ss.Row_Flags,
	runs:  []ss.Run, // texts point into block
	block: []u8,
}

@(private)
_history_init :: proc(cm: ^Cell_Mirror, allocator: runtime.Allocator) {
	cm.history = {allocator = allocator}
	cm.history.lines = make([dynamic]Stored_Line, allocator)
	grid.grid_set_history_source(&cm.term.grid, {fetch = _history_fetch, user = cm})
	_history_fit(cm)
}

@(private)
_history_destroy :: proc(cm: ^Cell_Mirror) {
	_history_clear(cm)
	delete(cm.history.lines)
}

@(private)
_history_clear :: proc(cm: ^Cell_Mirror) {
	h := &cm.history
	for &l in h.lines do _line_free(h, &l)
	clear(&h.lines)
	h.bytes = 0
}

// _history_fit sets the store's room: the history budget less the history
// rows the grid may make as cells, a sixteenth kept for the line list's
// growth (it doubles).
@(private)
_history_fit :: proc(cm: ^Cell_Mirror) {
	g := &cm.term.grid
	made := grid.HISTORY_CACHE_ROWS * g.col_count * (size_of(cell.Semantic_Cell) + size_of(cell.Direct_Color))
	room := max(ss.DEFAULT_HISTORY_MAX - made, ss.DEFAULT_HISTORY_MAX / 4)
	cm.history.limit = room - room / 16
}

// _history_put keeps row in place of what the store had for its line.
@(private)
_history_put :: proc(cm: ^Cell_Mirror, row: ss.Row) {
	h := &cm.history
	i, found := slice.binary_search_by(h.lines[:], row.line, proc(l: Stored_Line, line: ss.Line) -> slice.Ordering {
		return slice.cmp(l.line, line)
	})
	if found {
		_line_free(h, &h.lines[i])
		h.lines[i] = _line_make(h, row)
	} else {
		inject_at(&h.lines, i, _line_make(h, row))
	}
}

// _history_trim keeps history one unbroken run ending at the screen: lines
// older than what the core still has (top - core_history) stay only while
// no line is missing between them and the core's (a line the core dropped
// before this viewer got it never comes; what lies past that gap is an
// island). Then the oldest go past the limit. It tells the grid how much
// history there is; dropped = lines went.
@(private)
_history_trim :: proc(cm: ^Cell_Mirror, top: ss.Line, core_history: i64) -> (dropped: bool) {
	h := &cm.history
	drop := _islands(h.lines[:], top - core_history)
	for drop < len(h.lines) && h.lines[drop].line < top && h.bytes - _bytes_of(h.lines[:drop]) > h.limit do drop += 1
	for &l in h.lines[:drop] do _line_free(h, &l)
	remove_range(&h.lines, 0, drop)
	g := &cm.term.grid
	g.history_count = 0
	if len(h.lines) > 0 && h.lines[0].line < top do g.history_count = int(top - max(h.lines[0].line, 0))
	return drop > 0
}

// _islands: how many of the oldest lines lie past a gap below `reachable`
// (the oldest line the core can still send).
@(private = "file")
_islands :: proc(lines: []Stored_Line, reachable: ss.Line) -> int {
	i := len(lines)
	for i > 0 && lines[i - 1].line >= reachable do i -= 1 // lines the core can still fill around
	expect := reachable - 1
	for i > 0 && lines[i - 1].line == expect {
		i -= 1
		expect -= 1
	}
	return i
}

@(private = "file")
_bytes_of :: proc(lines: []Stored_Line) -> (n: int) {
	for l in lines do n += _line_bytes(l)
	return
}

// cells_history_full: the store has no room for older lines (asking the
// core for more history would only push others out).
cells_history_full :: proc(cm: ^Cell_Mirror) -> bool {
	return cm.history.bytes >= cm.history.limit
}

@(private = "file")
_history_fetch :: proc(user: rawptr, line: ss.Line, dst: ^grid.Row) -> bool {
	cm := (^Cell_Mirror)(user)
	h := &cm.history
	i, found := slice.binary_search_by(h.lines[:], line, proc(l: Stored_Line, line: ss.Line) -> slice.Ordering {
		return slice.cmp(l.line, line)
	})
	if !found do return false
	l := h.lines[i]
	_write_row(cm, dst, {line = l.line, flags = l.flags, runs = l.runs})
	return true
}

@(private = "file")
_line_make :: proc(h: ^History_Store, row: ss.Row) -> (l: Stored_Line) {
	text := 0
	for r in row.runs do text += len(r.text)
	l = {line = row.line, flags = row.flags}
	l.block = make([]u8, text, h.allocator)
	l.runs = make([]ss.Run, len(row.runs), h.allocator)
	at := 0
	for r, i in row.runs {
		n := copy(l.block[at:], r.text)
		l.runs[i] = {style = r.style, link = r.link, cells = r.cells, text = string(l.block[at:][:n])}
		at += n
	}
	h.bytes += _line_bytes(l)
	return
}

@(private = "file")
_line_free :: proc(h: ^History_Store, l: ^Stored_Line) {
	h.bytes -= _line_bytes(l^)
	delete(l.block, h.allocator)
	delete(l.runs, h.allocator)
	l^ = {}
}

@(private = "file")
_line_bytes :: proc(l: Stored_Line) -> int {
	return size_of(Stored_Line) + len(l.runs) * size_of(ss.Run) + len(l.block)
}
