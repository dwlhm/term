package session_wire

// Codecs of the automation payloads. A snapshot is written in pieces so the
// core can stream rows straight from its grid:
//   head · u32 n + n history rows · u32 n + n screen rows · u32 n + n links

import "base:runtime"
import codec "../ipc/codec"

enc_snapshot_req :: proc(w: ^codec.Wire_Writer, m: Snapshot_Request) {
	codec.ww_u32(w, m.id); codec.ww_u32(w, m.history); codec.ww_i64(w, m.since)
}

dec_snapshot_req :: proc(r: ^codec.Wire_Reader) -> (m: Snapshot_Request) {
	m.id, m.history, m.since = codec.wr_u32(r), codec.wr_u32(r), codec.wr_i64(r)
	return
}

enc_snapshot_head :: proc(w: ^codec.Wire_Writer, m: Snapshot) {
	codec.ww_u32(w, m.id); codec.ww_u64(w, m.gen)
	codec.ww_u16(w, m.cols); codec.ww_u16(w, m.rows); codec.ww_i64(w, m.top_line)
	codec.ww_u16(w, m.cursor_row); codec.ww_u16(w, m.cursor_col); codec.ww_u8(w, m.cursor_shape)
	codec.ww_bool(w, m.cursor_visible); codec.ww_bool(w, m.cursor_blinking)
	codec.ww_bool(w, m.alt_screen); codec.ww_bool(w, m.app_cursor); codec.ww_bool(w, m.bracketed_paste)
	codec.ww_bool(w, m.report_focus); codec.ww_bool(w, m.sync_output)
	codec.ww_u8(w, m.kitty_flags); codec.ww_u8(w, m.mouse_mode); codec.ww_u8(w, m.mouse_format)
	codec.ww_u8(w, u8(m.prompt_state)); codec.ww_bool(w, m.has_cmd_exit); codec.ww_i32(w, m.cmd_exit_code); codec.ww_u32(w, m.cmd_seq)
	codec.ww_i64(w, m.output_start); codec.ww_i64(w, m.output_end)
	codec.ww_bool(w, m.exited); codec.ww_i32(w, m.exit_code)
	codec.ww_u8(w, m.status_state); codec.ww_str(w, m.status_app); codec.ww_str(w, m.status_kind); codec.ww_str(w, m.status_msg)
	codec.ww_str(w, m.title); codec.ww_str(w, m.process)
	codec.ww_bool(w, m.history_truncated)
	codec.ww_u64(w, m.input_gen); codec.ww_u64(w, m.prompt_gen); codec.ww_u64(w, m.status_gen)
	codec.ww_u8(w, u8(m.state)); codec.ww_u8(w, u8(m.source)); codec.ww_bool(w, m.suspect)
	codec.ww_u32(w, m.finish_seq); codec.ww_u8(w, u8(m.finish_status))
	codec.ww_bool(w, m.has_finish_code); codec.ww_i32(w, m.finish_code)
}

@(private = "file")
_dec_snapshot_head :: proc(r: ^codec.Wire_Reader, m: ^Snapshot) {
	m.id, m.gen = codec.wr_u32(r), codec.wr_u64(r)
	m.cols, m.rows, m.top_line = codec.wr_u16(r), codec.wr_u16(r), codec.wr_i64(r)
	m.cursor_row, m.cursor_col, m.cursor_shape = codec.wr_u16(r), codec.wr_u16(r), codec.wr_u8(r)
	m.cursor_visible, m.cursor_blinking = codec.wr_bool(r), codec.wr_bool(r)
	m.alt_screen, m.app_cursor, m.bracketed_paste = codec.wr_bool(r), codec.wr_bool(r), codec.wr_bool(r)
	m.report_focus, m.sync_output = codec.wr_bool(r), codec.wr_bool(r)
	m.kitty_flags, m.mouse_mode, m.mouse_format = codec.wr_u8(r), codec.wr_u8(r), codec.wr_u8(r)
	ps := codec.wr_u8(r)
	if ps > u8(Prompt_State.Executing) do r.ok = false
	m.prompt_state = Prompt_State(ps)
	m.has_cmd_exit, m.cmd_exit_code, m.cmd_seq = codec.wr_bool(r), codec.wr_i32(r), codec.wr_u32(r)
	m.output_start, m.output_end = codec.wr_i64(r), codec.wr_i64(r)
	m.exited, m.exit_code = codec.wr_bool(r), codec.wr_i32(r)
	m.status_state, m.status_app, m.status_kind, m.status_msg = codec.wr_u8(r), codec.wr_str(r), codec.wr_str(r), codec.wr_str(r)
	m.title, m.process = codec.wr_str(r), codec.wr_str(r)
	m.history_truncated = codec.wr_bool(r)
	m.input_gen, m.prompt_gen, m.status_gen = codec.wr_u64(r), codec.wr_u64(r), codec.wr_u64(r)
	st := codec.wr_u8(r)
	if st < u8(Session_State.Prompt) || st > u8(Session_State.Idle) do r.ok = false
	m.state = Session_State(st)
	src := codec.wr_u8(r)
	if src < u8(State_Source.Pgrp) || src > u8(State_Source.Exit) do r.ok = false
	m.source = State_Source(src)
	m.suspect = codec.wr_bool(r)
	m.finish_seq = codec.wr_u32(r)
	fst := codec.wr_u8(r)
	if fst > u8(Finish_Status.Error) do r.ok = false
	m.finish_status = Finish_Status(fst)
	m.has_finish_code, m.finish_code = codec.wr_bool(r), codec.wr_i32(r)
}

enc_snap_row :: proc(w: ^codec.Wire_Writer, line: i64, wrap, prompt: bool, runs: []Snap_Run) {
	codec.ww_i64(w, line); codec.ww_bool(w, wrap); codec.ww_bool(w, prompt)
	codec.ww_u32(w, u32(len(runs)))
	for run in runs {
		codec.ww_u16(w, run.cells)
		s := run.style
		codec.ww_u8(w, s.fg); codec.ww_u8(w, s.bg)
		codec.ww_bool(w, s.has_fg_rgb); codec.ww_bool(w, s.has_bg_rgb)
		for b in s.fg_rgb do codec.ww_u8(w, b)
		for b in s.bg_rgb do codec.ww_u8(w, b)
		codec.ww_u8(w, s.style); codec.ww_u8(w, s.underline); codec.ww_u16(w, s.link)
		codec.ww_str(w, run.text)
	}
}

enc_snap_link :: proc(w: ^codec.Wire_Writer, l: Snap_Link) {
	codec.ww_u16(w, l.id); codec.ww_str(w, l.uri)
}

// enc_snapshot: a whole snapshot, as dec_snapshot reads it.
enc_snapshot :: proc(w: ^codec.Wire_Writer, m: Snapshot) {
	enc_snapshot_head(w, m)
	for rows in ([2][]Snap_Row{m.history, m.screen}) {
		codec.ww_u32(w, u32(len(rows)))
		for row in rows do enc_snap_row(w, row.line, row.wrap, row.prompt, row.runs)
	}
	codec.ww_u32(w, u32(len(m.links)))
	for l in m.links do enc_snap_link(w, l)
}

// dec_snapshot allocates the row, run and link slices from allocator; the
// strings are views into the payload.
dec_snapshot :: proc(r: ^codec.Wire_Reader, allocator: runtime.Allocator) -> (m: Snapshot) {
	_dec_snapshot_head(r, &m)
	m.history = _dec_rows(r, allocator)
	m.screen = _dec_rows(r, allocator)
	n := dec_count(r, 2 + 4)
	m.links = make([]Snap_Link, n, allocator)
	for &l in m.links do l = {codec.wr_u16(r), codec.wr_str(r)}
	return
}

@(private = "file")
_dec_rows :: proc(r: ^codec.Wire_Reader, allocator: runtime.Allocator) -> []Snap_Row {
	rows := make([]Snap_Row, dec_count(r, 8 + 2 + 4), allocator)
	for &row in rows {
		row.line, row.wrap, row.prompt = codec.wr_i64(r), codec.wr_bool(r), codec.wr_bool(r)
		row.runs = make([]Snap_Run, dec_count(r, 2 + 14 + 4), allocator)
		for &run in row.runs {
			run.cells = codec.wr_u16(r)
			s := &run.style
			s.fg, s.bg = codec.wr_u8(r), codec.wr_u8(r)
			s.has_fg_rgb, s.has_bg_rgb = codec.wr_bool(r), codec.wr_bool(r)
			for &b in s.fg_rgb do b = codec.wr_u8(r)
			for &b in s.bg_rgb do b = codec.wr_u8(r)
			s.style, s.underline, s.link = codec.wr_u8(r), codec.wr_u8(r), codec.wr_u16(r)
			run.text = codec.wr_str(r)
		}
	}
	return rows
}

enc_settle_req :: proc(w: ^codec.Wire_Writer, m: Settle_Request) {
	codec.ww_u32(w, m.id); codec.ww_u64(w, m.since); codec.ww_u32(w, m.quiet_ms); codec.ww_u32(w, m.timeout_ms)
}

dec_settle_req :: proc(r: ^codec.Wire_Reader) -> (m: Settle_Request) {
	m.id, m.since, m.quiet_ms, m.timeout_ms = codec.wr_u32(r), codec.wr_u64(r), codec.wr_u32(r), codec.wr_u32(r)
	return
}

enc_settle_result :: proc(w: ^codec.Wire_Writer, m: Settle_Result) {
	codec.ww_u32(w, m.id); codec.ww_u64(w, m.gen); codec.ww_bool(w, m.exited); codec.ww_i32(w, m.exit_code)
}

dec_settle_result :: proc(r: ^codec.Wire_Reader) -> (m: Settle_Result) {
	m.id, m.gen, m.exited, m.exit_code = codec.wr_u32(r), codec.wr_u64(r), codec.wr_bool(r), codec.wr_i32(r)
	return
}

enc_act_result :: proc(w: ^codec.Wire_Writer, m: Act_Result) {
	codec.ww_u32(w, m.id); codec.ww_u64(w, m.input_gen); codec.ww_u32(w, m.finish_seq); codec.ww_u32(w, m.block_id)
}

dec_act_result :: proc(r: ^codec.Wire_Reader) -> (m: Act_Result) {
	m.id, m.input_gen, m.finish_seq, m.block_id = codec.wr_u32(r), codec.wr_u64(r), codec.wr_u32(r), codec.wr_u32(r)
	return
}

enc_act_keys :: proc(w: ^codec.Wire_Writer, id: u32, keys: []Act_Key) {
	codec.ww_u32(w, id); codec.ww_u8(w, u8(Act_Kind.Keys)); codec.ww_u32(w, u32(len(keys)))
	for k in keys {
		enc_act_key(w, k)
	}
}

enc_act_text :: proc(w: ^codec.Wire_Writer, id: u32, text: string, paste: bool) {
	codec.ww_u32(w, id); codec.ww_u8(w, u8(Act_Kind.Text)); codec.ww_bool(w, paste); codec.ww_str(w, text)
}

enc_act_mouse :: proc(w: ^codec.Wire_Writer, id: u32, m: Act_Mouse) {
	codec.ww_u32(w, id); codec.ww_u8(w, u8(Act_Kind.Mouse))
	codec.ww_u8(w, m.kind); codec.ww_u8(w, m.button); codec.ww_u8(w, m.mods); codec.ww_u16(w, m.col); codec.ww_u16(w, m.row)
}

// An Act_Key on the wire: u8 key · u32 char · u8 mods. A key past the last
// Key decodes as is: the core refuses it.
enc_act_key :: proc(w: ^codec.Wire_Writer, k: Act_Key) {
	codec.ww_u8(w, u8(k.key)); codec.ww_u32(w, k.char); codec.ww_u8(w, transmute(u8)k.mods)
}

dec_act_key :: proc(r: ^codec.Wire_Reader) -> Act_Key {
	return {key = Key(codec.wr_u8(r)), char = codec.wr_u32(r), mods = transmute(Mods)codec.wr_u8(r)}
}

dec_act_mouse :: proc(r: ^codec.Wire_Reader) -> Act_Mouse {
	return {kind = codec.wr_u8(r), button = codec.wr_u8(r), mods = codec.wr_u8(r), col = codec.wr_u16(r), row = codec.wr_u16(r)}
}

enc_lease_event :: proc(w: ^codec.Wire_Writer, m: Lease_Event) {
	codec.ww_u32(w, m.id); codec.ww_u8(w, u8(m.kind)); codec.ww_bool(w, m.interrupt); codec.ww_u32(w, m.held); codec.ww_i32(w, m.exit_code); codec.ww_str(w, m.bytes)
}

dec_lease_event :: proc(r: ^codec.Wire_Reader) -> (m: Lease_Event) {
	m.id = codec.wr_u32(r)
	k := codec.wr_u8(r)
	if k < u8(Lease_Event_Kind.Human) || k > u8(Lease_Event_Kind.Removed) do r.ok = false
	m.kind = Lease_Event_Kind(k) if r.ok else .Human
	m.interrupt, m.held, m.exit_code, m.bytes = codec.wr_bool(r), codec.wr_u32(r), codec.wr_i32(r), codec.wr_str(r)
	return
}

enc_element_report :: proc(w: ^codec.Wire_Writer, m: Element_Report) {
	codec.ww_u32(w, m.ref)
	codec.ww_u8(w, m.role)
	codec.ww_u16(w, m.row); codec.ww_u16(w, m.col); codec.ww_u16(w, m.width); codec.ww_u16(w, m.height)
	codec.ww_u8(w, m.state)
	codec.ww_str(w, m.name)
	codec.ww_str(w, m.text)
}

dec_element_report :: proc(r: ^codec.Wire_Reader) -> (m: Element_Report) {
	m.ref = codec.wr_u32(r)
	m.role = codec.wr_u8(r)
	m.row, m.col, m.width, m.height = codec.wr_u16(r), codec.wr_u16(r), codec.wr_u16(r), codec.wr_u16(r)
	m.state = codec.wr_u8(r)
	m.name = codec.wr_str(r)
	m.text = codec.wr_str(r)
	return
}

enc_act_batch :: proc(
	w: ^codec.Wire_Writer,
	id: u32,
	items: []Act_Batch_Item,
) {
	codec.ww_u32(w, id)
	codec.ww_u8(w, u8(Act_Kind.Batch))
	codec.ww_u32(w, u32(len(items)))
	for &item in items {
		enc_act_batch_item(w, item)
	}
}

enc_act_target :: proc(w: ^codec.Wire_Writer, t: Act_Target) {
	codec.ww_u8(w, u8(t.kind))
	switch t.kind {
	case .Pos:
		codec.ww_u16(w, t.row)
		codec.ww_u16(w, t.col)
	case .Ref:
		codec.ww_u32(w, t.ref)
	case .Text:
		codec.ww_str(w, t.text)
	}
}

dec_act_target :: proc(r: ^codec.Wire_Reader) -> (t: Act_Target) {
	t.kind = Target_Kind(codec.wr_u8(r))
	switch t.kind {
	case .Pos:
		t.row = codec.wr_u16(r)
		t.col = codec.wr_u16(r)
	case .Ref:
		t.ref = codec.wr_u32(r)
	case .Text:
		t.text = codec.wr_str(r)
	}
	return
}

enc_act_batch_item :: proc(w: ^codec.Wire_Writer, item: Act_Batch_Item) {
	codec.ww_u8(w, u8(item.kind))
	switch item.kind {
	case .Keys:
		n := min(item.n_keys, ACT_KEYS_MAX)
		codec.ww_u32(w, u32(n))
		for i in 0 ..< n do enc_act_key(w, item.keys[i])
	case .Text:
		codec.ww_bool(w, item.paste)
		codec.ww_str(w, item.text)
	case .Raw:
		codec.ww_str(w, item.text)
	case .Click:
		enc_act_target(w, item.target)
		codec.ww_u8(w, item.button)
		codec.ww_bool(w, item.double)
	case .Scroll:
		enc_act_target(w, item.target)
		codec.ww_u8(w, item.dir)
		codec.ww_u16(w, item.count)
	case .Drag:
		enc_act_target(w, item.target)
		enc_act_target(w, item.to_target)
	}
}

dec_act_batch_item :: proc(r: ^codec.Wire_Reader) -> (item: Act_Batch_Item) {
	item.kind = Act_Item_Kind(codec.wr_u8(r))
	switch item.kind {
	case .Keys:
		n := int(codec.wr_u32(r))
		item.n_keys = min(n, ACT_KEYS_MAX)
		for i in 0 ..< item.n_keys {
			item.keys[i] = dec_act_key(r)
		}
	case .Text:
		item.paste = codec.wr_bool(r)
		item.text = codec.wr_str(r)
	case .Raw:
		item.text = codec.wr_str(r)
	case .Click:
		item.target = dec_act_target(r)
		item.button = codec.wr_u8(r)
		item.double = codec.wr_bool(r)
	case .Scroll:
		item.target = dec_act_target(r)
		item.dir = codec.wr_u8(r)
		item.count = codec.wr_u16(r)
	case .Drag:
		item.target = dec_act_target(r)
		item.to_target = dec_act_target(r)
	}
	return
}
