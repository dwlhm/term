package state_sync_build

// History a client is owed below top_line (D8): the backfill after a new
// epoch, the ranges it asks for, and lines that scrolled past or changed
// after they were sent. It goes out in frames, newest first, at most
// HISTORY_FRAME_BYTES a frame after the live rows; history_rows serves
// clients that fetch history outside frames.

import "core:mem"
import ss ".."
import terminal "../../../src/core/terminal"
import grid "../../../src/core/terminal/grid"

// _history adds what the client is owed below top_line, newest first and at
// most HISTORY_FRAME_BYTES a frame: the range it asked for, then the backfill
// up to budget.min. Lines that already left the ring end both.
@(private)
_history :: proc(b: ^_Builder, changed: ^[dynamic]ss.Row) -> bool {
	g, s := &b.t.grid, b.s
	oldest := g.scrolled - i64(g.history_count)
	room := u64(ss.HISTORY_FRAME_BYTES)
	for len(s.owed) > 0 && room > 0 {
		line := pop(&s.owed)
		if line < oldest {
			clear(&s.owed) // the rest is older still
			break
		}
		r := _history_row(b, line) or_return
		append(changed, r)
		room -= min(room, ss.row_size(r))
	}
	s.want_to = min(s.want_to, g.scrolled) // visible lines go out as live rows
	for s.want_to > s.want_from && room > 0 {
		line := s.want_to - 1
		if line < oldest {
			s.want_to = s.want_from
			break
		}
		r := _history_row(b, line) or_return
		append(changed, r)
		room -= min(room, ss.row_size(r))
		s.want_to = line
	}
	for !s.backfill_done && room > 0 {
		line := s.backfill_next - 1
		if line < oldest || s.backfill_bytes >= s.budget.min {
			s.backfill_done = true
			break
		}
		r := _history_row(b, line) or_return
		append(changed, r)
		size := ss.row_size(r)
		room -= min(room, size)
		s.backfill_bytes += size
		s.backfill_next = line
	}
	return true
}

@(private)
_history_row :: proc(b: ^_Builder, line: ss.Line) -> (ss.Row, bool) {
	gr := grid.grid_get_row(&b.t.grid, int(line - b.t.grid.scrolled))
	if gr == nil do return {line = line}, true
	return _row(b, gr, line)
}

// _settle_scrolled: lines that left the screen since the last frame are the
// client's history now. What it holds of them is dropped from sent; a line it
// never got, or holds at an older gen, becomes owed history.
@(private)
_settle_scrolled :: proc(b: ^_Builder, top: ss.Line) {
	s, g := b.s, &b.t.grid
	if !b.epoch_started {
		for line in max(s.top, top - i64(g.history_count)) ..< top {
			gr := grid.grid_get_row(g, int(line - top))
			gen, held := s.sent[{0, line}]
			if gr != nil && (!held || gen != u64(gr.generation)) do _owe(s, line)
		}
	}
	gone := make([dynamic]ss.Sent_Key, 0, 4, b.allocator)
	for key in s.sent do if key.line < top do append(&gone, key)
	for key in gone do delete_key(&s.sent, key)
	s.top = top
}

// _owe records one owed line; past the history a client can hold, the
// oldest ones go (they would leave its history anyway).
@(private)
_owe :: proc(s: ^ss.Attach_Sync, line: ss.Line) {
	if len(s.owed) >= grid.DEFAULT_SCROLLBACK do ordered_remove(&s.owed, 0)
	append(&s.owed, line)
}


// Defines: the styles and links rows outside a frame refer to that the
// client has no definition for yet.
Defines :: struct {
	styles: []ss.Style_Define,
	links:  []ss.Link_Define,
}

// history_rows reads lines [from, to) of a grid, oldest first, for clients
// that fetch history outside frames. truncated = some of them already left
// the core's history ring. .Bad_Range: an empty range or one past the newest
// line; .Unsupported: the style table is full (the next frame starts a new
// epoch, ask again after it).
history_rows :: proc(
	t: ^terminal.Terminal,
	s: ^ss.Attach_Sync,
	grid_id: ss.Grid_Id,
	from, to: ss.Line,
	allocator: mem.Allocator,
) -> (rows: []ss.Row, defs: Defines, truncated: bool, err: ss.Error) {
	g := &t.grid
	newest := g.scrolled + i64(g.row_count) - 1
	oldest := g.scrolled - i64(g.history_count)
	if grid_id != 0 || to <= from || from > newest do return nil, {}, false, .Bad_Range
	b := _Builder{t = t, s = s, allocator = allocator}
	_alloc(&b)
	out := make([dynamic]ss.Row, 0, int(min(to, newest + 1) - max(from, oldest)), allocator)
	for line in max(from, oldest) ..< min(to, newest + 1) {
		r, ok := _history_row(&b, line)
		if !ok {
			s.full = true
			return nil, {}, false, .Unsupported
		}
		append(&out, r)
	}
	return out[:], {styles = b.styles[:], links = b.links[:]}, from < oldest, .None
}
