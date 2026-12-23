package state_sync

// mirror_apply: how a frame changes a Screen_Mirror. Rows are kept by line, so
// a scroll only moves the window: rows leaving the top become history without
// any request, rows still on screen are not sent again (D2, D8).

// mirror_apply takes the mirror to f's state, copying what it keeps, so f's
// memory may be freed afterwards. A frame of a new core epoch, or with base_seq
// 0, replaces everything; any other frame must start from the frame applied
// last, else .Stale_Frame and nothing changes. Events go to out_events in
// arrival order and still point into f; Unknown_Event never reaches it (D12).
mirror_apply :: proc(m: ^Screen_Mirror, f: ^Frame, out_events: ^[dynamic]Event = nil) -> Error {
	if !_frame_lines_valid(f) do return .Bad_Range
	if !_frame_fits(m, f) do return .Too_Big
	new_epoch := client_accept(&m.client, f) or_return
	if new_epoch do _forget_epoch(m)
	for d in f.styles do m.styles[d.id] = d.style
	for d in f.links {
		if old, held := m.links[d.id]; held do _free_str(m, old)
		m.links[d.id] = _clone_str(m, d.uri)
	}
	for gc in f.grids do _apply_grid_change(m, gc)
	_apply_images(m, f)
	for &v in f.views do _apply_view(m, &v)
	m.cursor = f.cursor
	if h, changed := f.hints.?; changed {
		_free_str(m, m.hints.pointer)
		m.hints = h
		m.hints.pointer = _clone_str(m, h.pointer)
	}
	for ev in f.events do _apply_event(m, ev, out_events)
	return .None
}

// _frame_lines_valid: every line f names is one a core makes. A core's lines
// count the rows scrolled past since the grid began, so none is negative
// (min(Line) is the mirror's _ABSENT_LINE), and a top stays far enough below
// max(Line) that top + rows cannot overflow. Row offsets from top then fit.
@(private = "file")
_frame_lines_valid :: proc(f: ^Frame) -> bool {
	for v in f.views {
		if v.top_line < 0 || v.top_line > max(Line) - Line(max(u16)) do return false
		for row in v.changed do if row.line < 0 do return false
	}
	return true
}

// _frame_fits: the grids m would hold after f stay within what a core
// describes (MIRROR_MAX_GRIDS grids, MIRROR_SURFACE_CELLS surface cells). It
// runs before anything changes, so a refused frame leaves m as it was. Grid
// changes go before views, as mirror_apply applies them.
@(private = "file")
_frame_fits :: proc(m: ^Screen_Mirror, f: ^Frame) -> bool {
	_Held :: struct { id: Grid_Id, cells: int }
	held: [MIRROR_MAX_GRIDS]_Held
	n := 0
	find :: proc(held: []_Held, id: Grid_Id) -> int {
		for h, i in held do if h.id == id do return i
		return -1
	}
	cells :: proc(id: Grid_Id, rows, cols: int) -> int { return 0 if id == 0 else rows * max(cols, 1) }
	if f.base_seq != 0 && f.epoch == m.core_epoch {
		if len(m.grids) > MIRROR_MAX_GRIDS do return false
		for &g in m.grids {
			held[n] = {g.desc.id, cells(g.desc.id, len(g.visible), int(g.cols))}
			n += 1
		}
	}
	for gc in f.grids {
		i := find(held[:n], gc.desc.id)
		if gc.op == .Destroy {
			if i >= 0 {
				held[i] = held[n - 1]
				n -= 1
			}
			continue
		}
		if i >= 0 do continue
		if n == MIRROR_MAX_GRIDS do return false
		held[n] = {gc.desc.id, 0}
		n += 1
	}
	for v in f.views {
		i := find(held[:n], v.grid)
		if i < 0 {
			if n == MIRROR_MAX_GRIDS do return false
			i = n
			n += 1
		}
		held[i] = {v.grid, cells(v.grid, int(v.rows), int(v.cols))}
	}
	total := 0
	for h in held[:n] do total += h.cells
	return total <= MIRROR_SURFACE_CELLS
}

// _forget_epoch drops rows, history and tables: a new epoch means nothing the
// mirror holds is comparable any more (reflow, alt screen, restart).
@(private = "file")
_forget_epoch :: proc(m: ^Screen_Mirror) {
	for &g in m.grids {
		_drop_grid_rows(m, &g)
		_free_str(m, g.desc.title)
	}
	clear(&m.grids)
	clear(&m.styles)
	_free_links(m)
	_free_str(m, m.title)
	m.title = ""
	for _, &d in m.images do _free_define(m, &d)
	clear(&m.images)
	clear(&m.places)
}

// _apply_images keeps image definitions (without pixels: they travel apart)
// and placements; unplaces go before undefines, places after defines.
@(private = "file")
_apply_images :: proc(m: ^Screen_Mirror, f: ^Frame) {
	for &d in f.images {
		if old, held := &m.images[d.id]; held do _free_define(m, old)
		kept := d
		kept.frames = make([]Image_Frame, len(d.frames), m.allocator)
		for fr, i in d.frames {
			kept.frames[i] = fr
			kept.frames[i].rgba = nil
		}
		m.images[d.id] = kept
	}
	for id in f.unplaces do delete_key(&m.places, id)
	for id in f.undefines {
		if old, held := &m.images[id]; held do _free_define(m, old)
		delete_key(&m.images, id)
	}
	for p in f.places do m.places[p.id] = p
}

@(private = "file")
_free_define :: proc(m: ^Screen_Mirror, d: ^Image_Define) {
	delete(d.frames, m.allocator)
	d.frames = nil
}

// _apply_grid_change keeps a surface's description, or drops a closed one
// with its rows.
@(private = "file")
_apply_grid_change :: proc(m: ^Screen_Mirror, gc: Grid_Change) {
	for &g, i in m.grids {
		if g.desc.id != gc.desc.id do continue
		_free_str(m, g.desc.title)
		if gc.op == .Destroy {
			_drop_grid_rows(m, &g)
			ordered_remove(&m.grids, i)
			return
		}
		g.desc = gc.desc
		g.desc.title = _clone_str(m, gc.desc.title)
		return
	}
	if gc.op == .Destroy do return
	desc := gc.desc
	desc.title = _clone_str(m, gc.desc.title)
	append(&m.grids, Mirror_Grid{desc = desc, history = make([dynamic]Row, 0, 0, m.allocator)})
}

@(private = "file")
_apply_view :: proc(m: ^Screen_Mirror, v: ^Grid_View) {
	g := mirror_grid(m, v.grid)
	if g == nil {
		history := make([dynamic]Row, 0, 0, m.allocator)
		append(&m.grids, Mirror_Grid{desc = {id = v.grid, visible = true}, history = history})
		g = &m.grids[len(m.grids) - 1]
	}
	_move_window(m, g, v.top_line, int(v.rows))
	g.cols, g.history_count = v.cols, v.history_count
	for row in v.changed {
		if row.line < g.top_line {
			_history_insert(m, g, row)
			continue
		}
		i := int(row.line - g.top_line)
		if i >= len(g.visible) do continue
		if g.visible[i].line != _ABSENT_LINE do _row_free(m, g.visible[i])
		g.visible[i] = _clone_row(m, row)
	}
	_trim_history(m, g)
}

// _move_window re-seats the visible rows on [top, top + rows): rows above it
// become history, rows below it (the screen shrank) are dropped.
@(private = "file")
_move_window :: proc(m: ^Screen_Mirror, g: ^Mirror_Grid, top: Line, rows: int) {
	if top == g.top_line && rows == len(g.visible) do return
	old := g.visible
	g.visible = make([dynamic]Row, rows, rows, m.allocator)
	for &slot in g.visible do slot.line = _ABSENT_LINE
	for row in old {
		switch {
		case row.line == _ABSENT_LINE:
		case row.line < top:
			_history_insert_owned(m, g, row)
		case row.line < top + Line(rows):
			g.visible[int(row.line - top)] = row
		case:
			_row_free(m, row)
		}
	}
	delete(old)
	g.top_line, g.rows = top, u16(rows)
}

// _history_insert copies a row the core sent into the line-sorted history.
// One already held is kept only at the same gen: a new gen is what the core
// has for that line now (it changed after this mirror first got it).
@(private = "file")
_history_insert :: proc(m: ^Screen_Mirror, g: ^Mirror_Grid, row: Row) {
	if pos, found := _history_pos(g.history[:], row.line); found && g.history[pos].gen == row.gen do return
	_history_insert_owned(m, g, _clone_row(m, row))
}

// _history_insert_owned files a row the mirror already owns; a line it holds
// already is replaced. Scrolling appends, so the common case is the end.
@(private = "file")
_history_insert_owned :: proc(m: ^Screen_Mirror, g: ^Mirror_Grid, row: Row) {
	pos, found := _history_pos(g.history[:], row.line)
	if found {
		g.history_bytes -= row_size(g.history[pos])
		_row_free(m, g.history[pos])
		g.history[pos] = row
	} else {
		inject_at(&g.history, pos, row)
	}
	g.history_bytes += row_size(row)
}

@(private = "file")
_apply_event :: proc(m: ^Screen_Mirror, ev: Event, out: ^[dynamic]Event) {
	switch e in ev {
	case Unknown_Event:
		return
	case Title_Event:
		_free_str(m, m.title)
		m.title = _clone_str(m, e.text)
	case Notify_Event, Clipboard_Event, Bell_Event, Dropped_Event:
	}
	if out != nil do append(out, ev)
}
