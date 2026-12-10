package feature_session_proto

import ipc "../../../packages/ipc"

// HISTORY_META_MIN_BYTES: the fewest bytes enc_history_meta writes (both strings empty).
HISTORY_META_MIN_BYTES :: 4 + 1 + 4 + 1 + 4 + 1 + 4 + 8 + 8 + 4 + 1 + 1 + 1

enc_history_meta :: proc(w: ^ipc.Wire_Writer, m: History_Meta) {
	ipc.ww_u32(w, m.id)
	ipc.ww_u8(w, u8(m.source))
	ipc.ww_str(w, m.command)
	ipc.ww_bool(w, m.has_exit_code)
	ipc.ww_i32(w, m.exit_code)
	ipc.ww_u8(w, u8(m.status))
	ipc.ww_str(w, m.cwd)
	ipc.ww_i64(w, m.started_ns)
	ipc.ww_i64(w, m.ended_ns)
	ipc.ww_u32(w, m.lines)
	ipc.ww_bool(w, m.gap)
	ipc.ww_bool(w, m.alt)
	ipc.ww_bool(w, m.truncated)
}

dec_history_meta :: proc(r: ^ipc.Wire_Reader) -> (m: History_Meta) {
	m.id = ipc.wr_u32(r)
	src := ipc.wr_u8(r)
	if src > u8(Block_Source.Unstructured) do r.ok = false
	m.source = Block_Source(src)
	m.command = ipc.wr_str(r)
	m.has_exit_code = ipc.wr_bool(r)
	m.exit_code = ipc.wr_i32(r)
	st := ipc.wr_u8(r)
	if st > u8(Finish_Status.Error) do r.ok = false
	m.status = Finish_Status(st)
	m.cwd = ipc.wr_str(r)
	m.started_ns = ipc.wr_i64(r)
	m.ended_ns = ipc.wr_i64(r)
	m.lines = ipc.wr_u32(r)
	m.gap = ipc.wr_bool(r)
	m.alt = ipc.wr_bool(r)
	m.truncated = ipc.wr_bool(r)
	return
}

enc_history_list_req :: proc(w: ^ipc.Wire_Writer, m: History_List_Req) {
	ipc.ww_u32(w, m.session)
}

dec_history_list_req :: proc(r: ^ipc.Wire_Reader) -> (m: History_List_Req) {
	m.session = ipc.wr_u32(r)
	return
}

enc_history_list_result :: proc(w: ^ipc.Wire_Writer, m: History_List_Result) {
	ipc.ww_u32(w, u32(len(m.items)))
	for item in m.items {
		enc_history_meta(w, item)
	}
}

dec_history_list_result :: proc(r: ^ipc.Wire_Reader, allocator := context.temp_allocator) -> (m: History_List_Result) {
	n := dec_count(r, HISTORY_META_MIN_BYTES)
	if !r.ok || n == 0 do return
	items := make([]History_Meta, n, allocator)
	for i in 0..<n {
		items[i] = dec_history_meta(r)
		if !r.ok do break
	}
	m.items = items
	return
}

enc_history_read_req :: proc(w: ^ipc.Wire_Writer, m: History_Read_Req) {
	ipc.ww_u32(w, m.session)
	ipc.ww_u8(w, u8(m.sel))
	ipc.ww_u32(w, m.arg)
	ipc.ww_u32(w, m.from_line)
	ipc.ww_u32(w, m.max_lines)
}

dec_history_read_req :: proc(r: ^ipc.Wire_Reader) -> (m: History_Read_Req) {
	m.session = ipc.wr_u32(r)
	sel := ipc.wr_u8(r)
	if sel > u8(History_Sel.Id) do r.ok = false
	m.sel = History_Sel(sel)
	m.arg = ipc.wr_u32(r)
	m.from_line = ipc.wr_u32(r)
	m.max_lines = ipc.wr_u32(r)
	return
}

enc_history_block_result :: proc(w: ^ipc.Wire_Writer, m: History_Block_Result) {
	enc_history_meta(w, m.meta)
	ipc.ww_u32(w, m.total_lines)
	ipc.ww_u32(w, m.from_line)
	ipc.ww_u32(w, u32(len(m.lines)))
	for line in m.lines {
		ipc.ww_str(w, line)
	}
}

dec_history_block_result :: proc(r: ^ipc.Wire_Reader, allocator := context.temp_allocator) -> (m: History_Block_Result) {
	m.meta = dec_history_meta(r)
	m.total_lines = ipc.wr_u32(r)
	m.from_line = ipc.wr_u32(r)
	n := dec_count(r, 4)
	if !r.ok || n == 0 do return
	lines := make([]string, n, allocator)
	for i in 0..<n {
		lines[i] = ipc.wr_str(r)
		if !r.ok do break
	}
	m.lines = lines
	return
}
