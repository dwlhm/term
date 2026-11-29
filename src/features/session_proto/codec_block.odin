package feature_session_proto

import "base:runtime"
import ipc "../../platform/ipc"

enc_block_event_header :: proc(w: ^ipc.Wire_Writer, m: Block_Event, num_lines: int) {
	ipc.ww_u32(w, m.session_id)
	ipc.ww_u32(w, m.block_id)
	ipc.ww_u8(w, u8(m.kind))
	ipc.ww_u8(w, u8(m.source))
	ipc.ww_str(w, m.command)
	ipc.ww_bool(w, m.has_exit_code)
	ipc.ww_i32(w, m.exit_code)
	ipc.ww_u8(w, u8(m.status))
	ipc.ww_str(w, m.cwd)
	ipc.ww_i64(w, m.started_ns)
	ipc.ww_i64(w, m.ended_ns)
	ipc.ww_bool(w, m.alt)
	ipc.ww_bool(w, m.cont_head)
	ipc.ww_bool(w, m.cont_tail)
	ipc.ww_u32(w, u32(num_lines))
}

enc_block_event :: proc(w: ^ipc.Wire_Writer, m: Block_Event) {
	enc_block_event_header(w, m, len(m.lines))
	for line in m.lines {
		ipc.ww_str(w, line)
	}
}

dec_block_event :: proc(r: ^ipc.Wire_Reader, allocator := context.temp_allocator) -> (m: Block_Event) {
	m.session_id = ipc.wr_u32(r)
	m.block_id = ipc.wr_u32(r)
	k := ipc.wr_u8(r)
	if k < u8(Block_Kind.Complete) || k > u8(Block_Kind.Gap) do r.ok = false
	m.kind = Block_Kind(k)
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
	m.alt = ipc.wr_bool(r)
	m.cont_head = ipc.wr_bool(r)
	m.cont_tail = ipc.wr_bool(r)
	n_lines := ipc.wr_u32(r)
	if r.ok && n_lines > 0 {
		lines := make([]string, int(n_lines), allocator)
		for i in 0..<int(n_lines) {
			lines[i] = ipc.wr_str(r)
			if !r.ok do break
		}
		m.lines = lines
	}
	return
}

enc_block_sub_req :: proc(w: ^ipc.Wire_Writer, m: Block_Sub_Request) {
	ipc.ww_u32(w, m.id)
	ipc.ww_bool(w, m.enable)
}

dec_block_sub_req :: proc(r: ^ipc.Wire_Reader) -> (m: Block_Sub_Request) {
	m.id = ipc.wr_u32(r)
	m.enable = ipc.wr_bool(r)
	return
}
