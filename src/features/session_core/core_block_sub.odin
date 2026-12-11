package feature_session_core

import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"

core_viewer_block_sub :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Block_Sub_Request
	if !ipc.request_decode(req, &m, proto.dec_block_sub_req) do return
	s := _target(c, req, m.id, false)
	if s == nil do return
	v_idx := core_viewer_index(c, req.peer)
	if v_idx < 0 {
		core_viewer_fail(c, req, .Bad_Request, "unknown viewer peer")
		return
	}
	if m.enable {
		s.block_sub_mask += {v_idx}
		s.block_gap_mask -= {v_idx}
		s.block_gap_id[v_idx] = 0
	} else {
		s.block_sub_mask -= {v_idx}
		s.block_gap_mask -= {v_idx}
		s.block_gap_id[v_idx] = 0
	}
	_ok(c, req)
}

core_viewer_index :: proc(c: ^Core, peer: ipc.Peer) -> int {
	for &v, i in c.viewers do if v.used && v.peer == peer do return i
	return -1
}

core_block_sub_viewer_drop :: proc(c: ^Core, v_idx: int) {
	if v_idx < 0 || v_idx >= CORE_MAX_VIEWERS do return
	for &s in c.sessions {
		if !s.used do continue
		s.block_sub_mask -= {v_idx}
		s.block_gap_mask -= {v_idx}
		s.block_gap_id[v_idx] = 0
	}
}
