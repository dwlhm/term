package session_wire

import codec "../ipc/codec"

enc_block_event_header :: proc(w: ^codec.Wire_Writer, m: Block_Event, num_lines: int) {
	codec.ww_u32(w, m.session_id)
	codec.ww_u32(w, m.block_id)
	codec.ww_u8(w, u8(m.kind))
	codec.ww_u8(w, u8(m.source))
	codec.ww_str(w, m.command)
	codec.ww_bool(w, m.has_exit_code)
	codec.ww_i32(w, m.exit_code)
	codec.ww_u8(w, u8(m.status))
	codec.ww_str(w, m.cwd)
	codec.ww_i64(w, m.started_ns)
	codec.ww_i64(w, m.ended_ns)
	codec.ww_bool(w, m.alt)
	codec.ww_bool(w, m.cont_head)
	codec.ww_bool(w, m.cont_tail)
	codec.ww_u32(w, u32(num_lines))
}

enc_block_event :: proc(w: ^codec.Wire_Writer, m: Block_Event) {
	enc_block_event_header(w, m, len(m.lines))
	for line in m.lines {
		codec.ww_str(w, line)
	}
}

dec_block_event :: proc(r: ^codec.Wire_Reader, allocator := context.temp_allocator) -> (m: Block_Event) {
	m.session_id = codec.wr_u32(r)
	m.block_id = codec.wr_u32(r)
	k := codec.wr_u8(r)
	if k < u8(Block_Kind.Complete) || k > u8(Block_Kind.Gap) do r.ok = false
	m.kind = Block_Kind(k)
	src := codec.wr_u8(r)
	if src > u8(Block_Source.Unstructured) do r.ok = false
	m.source = Block_Source(src)
	m.command = codec.wr_str(r)
	m.has_exit_code = codec.wr_bool(r)
	m.exit_code = codec.wr_i32(r)
	st := codec.wr_u8(r)
	if st > u8(Finish_Status.Error) do r.ok = false
	m.status = Finish_Status(st)
	m.cwd = codec.wr_str(r)
	m.started_ns = codec.wr_i64(r)
	m.ended_ns = codec.wr_i64(r)
	m.alt = codec.wr_bool(r)
	m.cont_head = codec.wr_bool(r)
	m.cont_tail = codec.wr_bool(r)
	n_lines := dec_count(r, 4)
	if r.ok && n_lines > 0 {
		lines := make([]string, n_lines, allocator)
		for i in 0..<n_lines {
			lines[i] = codec.wr_str(r)
			if !r.ok do break
		}
		m.lines = lines
	}
	return
}

enc_block_sub_req :: proc(w: ^codec.Wire_Writer, m: Block_Sub_Request) {
	codec.ww_u32(w, m.id)
	codec.ww_bool(w, m.enable)
}

dec_block_sub_req :: proc(r: ^codec.Wire_Reader) -> (m: Block_Sub_Request) {
	m.id = codec.wr_u32(r)
	m.enable = codec.wr_bool(r)
	return
}
