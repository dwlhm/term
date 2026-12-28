package state_sync_wire

// Frame → bytes. One frame is one message; its records follow the model
// catalog (spec 1 §7): BEGIN, STYLE*, LINK*, VIEW*, CURSOR, HINTS?, GRID*,
// IMAGE*, PLACE*, UNPLACE*, EVENT*.

import ss ".."

REC_BEGIN   :: u8(1)
REC_STYLE   :: u8(2)
REC_LINK    :: u8(3)
REC_VIEW    :: u8(4)
REC_CURSOR  :: u8(5)
REC_HINTS   :: u8(6)
REC_GRID    :: u8(7)
REC_IMAGE   :: u8(8)
REC_PLACE   :: u8(9)
REC_UNPLACE :: u8(10)
REC_EVENT   :: u8(11)
REC_UNDEFINE :: u8(12)

EVENT_TITLE     :: u16(1)
EVENT_NOTIFY    :: u16(2)
EVENT_CLIPBOARD :: u16(3)
EVENT_BELL      :: u16(4)
EVENT_DROPPED   :: u16(5)

// encode_frame appends f as one message to out.
encode_frame :: proc(f: ^ss.Frame, out: ^[dynamic]u8) {
	w := Writer{out}
	at := begin_record(w, REC_BEGIN)
	put_u64(w, f.seq); put_u64(w, f.base_seq); put_u32(w, f.epoch)
	end_record(w, at)
	for d in f.styles {
		at = begin_record(w, REC_STYLE)
		put_u16(w, d.id); _put_style(w, d.style)
		end_record(w, at)
	}
	for d in f.links {
		at = begin_record(w, REC_LINK)
		put_u16(w, d.id); put_str(w, d.uri)
		end_record(w, at)
	}
	for &v in f.views do _put_view(w, &v)
	at = begin_record(w, REC_CURSOR)
	_put_cursor(w, f.cursor)
	end_record(w, at)
	if h, has := f.hints.?; has {
		at = begin_record(w, REC_HINTS)
		_put_hints(w, h)
		end_record(w, at)
	}
	_put_objects(w, f)
}

@(private = "file")
_put_objects :: proc(w: Writer, f: ^ss.Frame) {
	for g in f.grids {
		at := begin_record(w, REC_GRID)
		put_u8(w, u8(g.op)); _put_grid_desc(w, g.desc)
		end_record(w, at)
	}
	for &img in f.images do _put_image(w, &img)
	for p in f.places {
		at := begin_record(w, REC_PLACE)
		put_u32(w, p.id); put_u32(w, p.image); put_u16(w, u16(p.grid)); put_i64(w, p.line)
		put_u16(w, p.col); put_u16(w, p.cols); put_u16(w, p.rows); put_i32(w, p.z)
		for v in p.src do put_u32(w, v)
		put_u16(w, p.cell_x_offset); put_u16(w, p.cell_y_offset)
		end_record(w, at)
	}
	for id in f.unplaces {
		at := begin_record(w, REC_UNPLACE)
		put_u32(w, id)
		end_record(w, at)
	}
	for id in f.undefines {
		at := begin_record(w, REC_UNDEFINE)
		put_u32(w, id)
		end_record(w, at)
	}
	for ev in f.events do _put_event(w, ev)
}

@(private = "file")
_put_view :: proc(w: Writer, v: ^ss.Grid_View) {
	at := begin_record(w, REC_VIEW)
	put_u16(w, u16(v.grid)); put_i64(w, v.top_line); put_i64(w, v.history_count)
	put_u16(w, v.rows); put_u16(w, v.cols)
	put_u32(w, u32(len(v.changed)))
	for row in v.changed do put_row(w, row)
	end_record(w, at)
}

// put_row: one row as ROWS and HISTORY_ROWS carry it.
put_row :: proc(w: Writer, row: ss.Row) {
	put_i64(w, row.line); put_u64(w, row.gen); put_u8(w, transmute(u8)row.flags)
	put_u32(w, u32(len(row.runs)))
	for run in row.runs {
		put_u16(w, run.style); put_u16(w, run.link); put_u16(w, run.cells); put_str(w, run.text)
	}
}

@(private = "file")
_put_color :: proc(w: Writer, c: ss.Color) {
	put_u8(w, u8(c.kind)); put_u8(w, c.index); put_u8(w, c.rgb[0]); put_u8(w, c.rgb[1]); put_u8(w, c.rgb[2])
}

@(private = "file")
_put_style :: proc(w: Writer, s: ss.Style) {
	_put_color(w, s.fg); _put_color(w, s.bg); _put_color(w, s.underline_color)
	put_u8(w, u8(s.underline)); put_u8(w, transmute(u8)s.flags)
	put_u8(w, 1 if s.overline else 0) // tail field: decorations, bit 0 overline
}

@(private = "file")
_put_cursor :: proc(w: Writer, c: ss.Cursor) {
	put_u16(w, u16(c.grid)); put_u16(w, c.row); put_u16(w, c.col)
	put_u8(w, u8(c.shape)); put_bool(w, c.blink); put_bool(w, c.visible)
}

@(private = "file")
_put_hints :: proc(w: Writer, h: ss.Ui_Hints) {
	put_bool(w, h.mouse_captured); put_bool(w, h.alt_screen); put_bool(w, h.sync_output)
	put_str(w, h.pointer)
	for b in h.default_fg do put_u8(w, b)
	for b in h.default_bg do put_u8(w, b)
	put_u8(w, h.scroll_lines)
	m := h.input_modes
	put_bool(w, m.key.app_cursor); put_u8(w, m.key.kitty_flags)
	put_u8(w, u8(m.mouse.mode)); put_u8(w, u8(m.mouse.format))
	put_bool(w, m.bracketed_paste); put_bool(w, m.report_focus)
	put_u16(w, u16(h.focused_grid))
	put_u8(w, m.key.modify_other_keys)
	put_u8(w, transmute(u8)h.colors_set)
	for b in h.cursor_color do put_u8(w, b)
	put_bool(w, h.reverse_video)
	put_bool(w, m.key.keypad_app)
	// tail: the palette entries the program set, u16 n · n × (u8 index · 3 × u8 rgb)
	n := 0
	for word in h.palette.set do n += int(card(transmute(bit_set[0..<64; u64])word))
	put_u16(w, u16(n))
	for i in 0 ..< 256 {
		if h.palette.set[i >> 6] & (u64(1) << uint(i & 63)) == 0 do continue
		put_u8(w, u8(i))
		for b in h.palette.rgb[i] do put_u8(w, b)
	}
	put_u8(w, h.progress.state); put_u8(w, h.progress.value) // tail: OSC 9;4
	put_u32(w, h.icon_image) // tail: OSC 8403 program icon KGP image id
}

@(private = "file")
_put_grid_desc :: proc(w: Writer, d: ss.Grid_Desc) {
	put_u16(w, u16(d.id)); put_u8(w, u8(d.kind)); put_u16(w, u16(d.parent))
	put_u8(w, d.dir); put_u8(w, d.ratio); put_i32(w, d.z); put_u8(w, d.anchor)
	for v in d.rect do put_i32(w, v)
	put_u8(w, d.chrome); put_bool(w, d.visible); put_str(w, d.title)
	put_u32(w, d.image); put_u8(w, d.fit)
	put_u8(w, transmute(u8)d.flags) // tail
}

@(private = "file")
_put_image :: proc(w: Writer, img: ^ss.Image_Define) {
	at := begin_record(w, REC_IMAGE)
	put_u32(w, img.id); put_u32(w, img.width); put_u32(w, img.height); put_u64(w, img.hash)
	put_u8(w, img.anim); put_u32(w, img.loops); put_u32(w, img.current)
	put_u32(w, u32(len(img.frames)))
	for fr in img.frames {
		put_u32(w, fr.delay_ms); put_u32(w, fr.x); put_u32(w, fr.y); put_u32(w, fr.width); put_u32(w, fr.height)
		put_u8(w, fr.composition); put_u8(w, fr.channels); put_u64(w, fr.hash); put_u32(w, fr.size)
	}
	end_record(w, at)
}

@(private = "file")
_put_event :: proc(w: Writer, ev: ss.Event) {
	at := begin_record(w, REC_EVENT)
	switch e in ev {
	case ss.Title_Event:     put_u16(w, EVENT_TITLE); put_str(w, e.text)
	case ss.Notify_Event:    put_u16(w, EVENT_NOTIFY); put_str(w, e.title); put_str(w, e.body)
	case ss.Clipboard_Event: put_u16(w, EVENT_CLIPBOARD); put_u8(w, e.target); put_bytes(w, e.data)
	case ss.Bell_Event:      put_u16(w, EVENT_BELL)
	case ss.Dropped_Event:   put_u16(w, EVENT_DROPPED); put_u32(w, e.count)
	case ss.Unknown_Event:   put_u16(w, e.kind); append(w.buf, ..e.body)
	}
	end_record(w, at)
}
