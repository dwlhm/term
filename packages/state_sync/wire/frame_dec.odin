package state_sync_wire

// bytes → Frame. Strings and byte runs are views into the message; slices
// come from allocator. Records of a kind this decoder does not know are
// skipped, and so are fields after the ones it reads (D12).

import "core:mem"
import ss ".."
import parser "../../../src/core/terminal/parser"
import cell "../../../src/core/terminal/cell"
import ipc "../../../src/platform/ipc"

// decode_frame reads one frame message; false = the message is malformed.
decode_frame :: proc(msg: []u8, f: ^ss.Frame, allocator: mem.Allocator) -> bool {
	f^ = {}
	d := _Dec{allocator = allocator}
	d.styles = make([dynamic]ss.Style_Define, allocator)
	d.links = make([dynamic]ss.Link_Define, allocator)
	d.views = make([dynamic]ss.Grid_View, allocator)
	d.grids = make([dynamic]ss.Grid_Change, allocator)
	d.images = make([dynamic]ss.Image_Define, allocator)
	d.places = make([dynamic]ss.Placement, allocator)
	d.unplaces = make([dynamic]u32, allocator)
	d.undefines = make([dynamic]u32, allocator)
	d.events = make([dynamic]ss.Event, allocator)
	r := ipc.wire_reader(msg)
	begun := false
	for rec in next_record(&r) {
		b := ipc.wire_reader(rec.body)
		if rec.kind == REC_BEGIN {
			f.seq, f.base_seq, f.epoch = ipc.wr_u64(&b), ipc.wr_u64(&b), ipc.wr_u32(&b)
			begun = true
		} else if !_record(&d, f, rec.kind, &b) {
			return false
		}
		if !b.ok do return false
	}
	f.styles, f.links, f.views, f.grids = d.styles[:], d.links[:], d.views[:], d.grids[:]
	f.images, f.places, f.unplaces, f.events = d.images[:], d.places[:], d.unplaces[:], d.events[:]
	f.undefines = d.undefines[:]
	return r.ok && begun
}

@(private = "file")
_Dec :: struct {
	allocator: mem.Allocator,
	styles:    [dynamic]ss.Style_Define,
	links:     [dynamic]ss.Link_Define,
	views:     [dynamic]ss.Grid_View,
	grids:     [dynamic]ss.Grid_Change,
	images:    [dynamic]ss.Image_Define,
	places:    [dynamic]ss.Placement,
	unplaces:  [dynamic]u32,
	undefines: [dynamic]u32,
	events:    [dynamic]ss.Event,
}

// _record decodes one record into d or f; an unknown kind is skipped.
@(private = "file")
_record :: proc(d: ^_Dec, f: ^ss.Frame, kind: u8, b: ^ipc.Wire_Reader) -> bool {
	switch kind {
	case REC_STYLE:   append(&d.styles, ss.Style_Define{id = ipc.wr_u16(b), style = _style(b)})
	case REC_LINK:    append(&d.links, ss.Link_Define{id = ipc.wr_u16(b), uri = ipc.wr_str(b)})
	case REC_VIEW:    return _view(d, b)
	case REC_CURSOR:  f.cursor = _cursor(b)
	case REC_HINTS:   f.hints = _hints(b)
	case REC_GRID:    append(&d.grids, ss.Grid_Change{op = ss.Grid_Op(min(ipc.wr_u8(b), u8(max(ss.Grid_Op)))), desc = _grid_desc(b)})
	case REC_IMAGE:   return _image(d, b)
	case REC_PLACE:   append(&d.places, _place(b))
	case REC_UNPLACE: append(&d.unplaces, ipc.wr_u32(b))
	case REC_UNDEFINE: append(&d.undefines, ipc.wr_u32(b))
	case REC_EVENT:   append(&d.events, _event(b))
	}
	return true
}

@(private = "file")
_view :: proc(d: ^_Dec, b: ^ipc.Wire_Reader) -> bool {
	v := ss.Grid_View{grid = ss.Grid_Id(ipc.wr_u16(b)), top_line = ipc.wr_i64(b), history_count = ipc.wr_i64(b)}
	v.rows, v.cols = ipc.wr_u16(b), ipc.wr_u16(b)
	n := int(ipc.wr_u32(b))
	if !b.ok || n > len(b.buf) - b.off do return false // each row takes bytes: n is bounded
	rows := make([]ss.Row, n, d.allocator)
	for &row in rows do row = get_row(b, d.allocator) or_return
	v.changed = rows
	append(&d.views, v)
	return true
}

// get_row reads what put_row wrote; false = malformed.
get_row :: proc(b: ^ipc.Wire_Reader, allocator: mem.Allocator) -> (row: ss.Row, ok: bool) {
	row.line, row.gen = ipc.wr_i64(b), ipc.wr_u64(b)
	row.flags = transmute(ss.Row_Flags)ipc.wr_u8(b)
	n := int(ipc.wr_u32(b))
	if !b.ok || n > len(b.buf) - b.off do return {}, false
	runs := make([]ss.Run, n, allocator)
	for &run in runs {
		run = {style = ipc.wr_u16(b), link = ipc.wr_u16(b), cells = ipc.wr_u16(b), text = ipc.wr_str(b)}
	}
	row.runs = runs
	return row, b.ok
}

@(private = "file")
_color :: proc(b: ^ipc.Wire_Reader) -> ss.Color {
	c := ss.Color{kind = ss.Color_Kind(ipc.wr_u8(b)), index = ipc.wr_u8(b)}
	c.rgb = {ipc.wr_u8(b), ipc.wr_u8(b), ipc.wr_u8(b)}
	if c.kind > max(ss.Color_Kind) do c = {}
	return c
}

@(private = "file")
_style :: proc(b: ^ipc.Wire_Reader) -> (s: ss.Style) {
	s.fg, s.bg, s.underline_color = _color(b), _color(b), _color(b)
	s.underline = cell.Underline_Style(min(ipc.wr_u8(b), u8(max(cell.Underline_Style))))
	s.flags = transmute(cell.Style_Flags)ipc.wr_u8(b)
	if b.off < len(b.buf) do s.overline = ipc.wr_u8(b) & 1 != 0 // tail field: decorations (unknown bits dropped)
	return
}

@(private = "file")
_cursor :: proc(b: ^ipc.Wire_Reader) -> (c: ss.Cursor) {
	c.grid, c.row, c.col = ss.Grid_Id(ipc.wr_u16(b)), ipc.wr_u16(b), ipc.wr_u16(b)
	c.shape = parser.Cursor_Shape(min(ipc.wr_u8(b), u8(max(parser.Cursor_Shape))))
	c.blink, c.visible = ipc.wr_bool(b), ipc.wr_bool(b)
	return
}

@(private = "file")
_hints :: proc(b: ^ipc.Wire_Reader) -> (h: ss.Ui_Hints) {
	h.mouse_captured, h.alt_screen, h.sync_output = ipc.wr_bool(b), ipc.wr_bool(b), ipc.wr_bool(b)
	h.pointer = ipc.wr_str(b)
	for &v in h.default_fg do v = ipc.wr_u8(b)
	for &v in h.default_bg do v = ipc.wr_u8(b)
	h.scroll_lines = ipc.wr_u8(b)
	m := &h.input_modes
	m.key.app_cursor, m.key.kitty_flags = ipc.wr_bool(b), ipc.wr_u8(b)
	m.mouse.mode = parser.Mouse_Tracking_Mode(min(ipc.wr_u8(b), u8(max(parser.Mouse_Tracking_Mode))))
	m.mouse.format = parser.Mouse_Format(min(ipc.wr_u8(b), u8(max(parser.Mouse_Format))))
	m.bracketed_paste, m.report_focus = ipc.wr_bool(b), ipc.wr_bool(b)
	if b.off < len(b.buf) do h.focused_grid = ss.Grid_Id(ipc.wr_u16(b)) // tail field
	if b.off < len(b.buf) do m.key.modify_other_keys = min(ipc.wr_u8(b), 2) // tail field
	if b.off < len(b.buf) { // tail fields: the dynamic colours set (unknown bits dropped), the cursor colour
		h.colors_set = transmute(ss.Dynamic_Color_Set)ipc.wr_u8(b) & {.Foreground, .Background, .Cursor}
		for &v in h.cursor_color do v = ipc.wr_u8(b)
	}
	if b.off < len(b.buf) do h.reverse_video = ipc.wr_bool(b) // tail field
	if b.off < len(b.buf) do m.key.keypad_app = ipc.wr_bool(b) // tail field: DECKPAM
	if b.off < len(b.buf) { // tail field: the palette entries the program set
		n := int(ipc.wr_u16(b))
		for _ in 0 ..< n {
			i := ipc.wr_u8(b)
			rgb := [3]u8{ipc.wr_u8(b), ipc.wr_u8(b), ipc.wr_u8(b)}
			if !b.ok do break // a short record: decode_frame rejects the frame
			h.palette.rgb[i] = rgb
			h.palette.set[i >> 6] |= u64(1) << (i & 63)
		}
	}
	if len(b.buf) - b.off >= 2 { // tail field: OSC 9;4 progress, read only whole (an unknown state reads as none)
		st, v := ipc.wr_u8(b), ipc.wr_u8(b)
		if st <= 4 do h.progress = {state = st, value = min(v, 100)}
	}
	return
}

@(private = "file")
_grid_desc :: proc(b: ^ipc.Wire_Reader) -> (d: ss.Grid_Desc) {
	d.id, d.kind, d.parent = ss.Grid_Id(ipc.wr_u16(b)), ss.Grid_Kind(min(ipc.wr_u8(b), u8(max(ss.Grid_Kind)))), ss.Grid_Id(ipc.wr_u16(b))
	d.dir, d.ratio, d.z, d.anchor = ipc.wr_u8(b), ipc.wr_u8(b), ipc.wr_i32(b), ipc.wr_u8(b)
	for &v in d.rect do v = ipc.wr_i32(b)
	d.chrome, d.visible, d.title = ipc.wr_u8(b), ipc.wr_bool(b), ipc.wr_str(b)
	if b.off < len(b.buf) {
		d.image = ipc.wr_u32(b)
		d.fit = ipc.wr_u8(b)
	}
	return
}

@(private = "file")
_image :: proc(d: ^_Dec, b: ^ipc.Wire_Reader) -> bool {
	img := ss.Image_Define{id = ipc.wr_u32(b), width = ipc.wr_u32(b), height = ipc.wr_u32(b), hash = ipc.wr_u64(b)}
	img.anim, img.loops, img.current = ipc.wr_u8(b), ipc.wr_u32(b), ipc.wr_u32(b)
	n := int(ipc.wr_u32(b))
	if !b.ok || n > len(b.buf) - b.off do return false
	frames := make([]ss.Image_Frame, n, d.allocator)
	for &fr in frames {
		fr.delay_ms, fr.x, fr.y, fr.width, fr.height = ipc.wr_u32(b), ipc.wr_u32(b), ipc.wr_u32(b), ipc.wr_u32(b), ipc.wr_u32(b)
		fr.composition, fr.channels, fr.hash, fr.size = ipc.wr_u8(b), ipc.wr_u8(b), ipc.wr_u64(b), ipc.wr_u32(b)
	}
	img.frames = frames
	append(&d.images, img)
	return b.ok
}

@(private = "file")
_place :: proc(b: ^ipc.Wire_Reader) -> (p: ss.Placement) {
	p.id, p.image, p.grid, p.line = ipc.wr_u32(b), ipc.wr_u32(b), ss.Grid_Id(ipc.wr_u16(b)), ipc.wr_i64(b)
	p.col, p.cols, p.rows, p.z = ipc.wr_u16(b), ipc.wr_u16(b), ipc.wr_u16(b), ipc.wr_i32(b)
	for &v in p.src do v = ipc.wr_u32(b)
	if b.off + 4 <= len(b.buf) {
		p.cell_x_offset, p.cell_y_offset = ipc.wr_u16(b), ipc.wr_u16(b)
	}
	return
}

@(private = "file")
_event :: proc(b: ^ipc.Wire_Reader) -> ss.Event {
	kind := ipc.wr_u16(b)
	switch kind {
	case EVENT_TITLE:     return ss.Title_Event{text = ipc.wr_str(b)}
	case EVENT_NOTIFY:    return ss.Notify_Event{title = ipc.wr_str(b), body = ipc.wr_str(b)}
	case EVENT_CLIPBOARD: return ss.Clipboard_Event{target = ipc.wr_u8(b), data = ipc.wr_bytes(b)}
	case EVENT_BELL:      return ss.Bell_Event{}
	}
	return ss.Unknown_Event{kind = kind, body = b.buf[b.off:]}
}
