package feature_session_core

// Command blocks (packages/headless/block.odin makes them): a viewer
// subscribes per session (MSG_BLOCK_SUB) and gets each block event the
// engine makes as MSG_BLOCK while its grant lets it read the session. A
// viewer whose connection is full misses events: it gets one Gap naming the
// first missed block before the next event it has room for.

import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import hl "../../../packages/headless"
import codec "../../../packages/ipc/codec"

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

// core_block_send encodes a block event and sends it to every subscriber.
core_block_send :: proc(c: ^Core, b: hl.Block) {
	s := core_session_find(c, b.event.session_id)
	if s == nil do return
	w := codec.wire_writer(c.msg)
	proto.enc_block_event(&w, b.event)
	ensure(w.ok, "a block event fits CORE_ANSWER_MAX: hl.BLOCK_CAP_* bound it")
	_emit_to_subscribers(c, s, b.event.block_id, codec.wire_bytes_written(&w))
}

@(private = "file")
_emit_to_subscribers :: proc(c: ^Core, s: ^Core_Session, block_id: u32, payload: []u8) {
	gap_buf: [64]u8
	w_gap := codec.wire_writer(gap_buf[:])
	proto.enc_block_event(&w_gap, proto.Block_Event{session_id = s.id, block_id = 0, kind = .Gap})
	gap_payload_len := len(codec.wire_bytes_written(&w_gap))

	for &v, i in c.viewers {
		if !v.used || i not_in s.block_sub_mask || !core_viewer_may_read(&v, s, c.clock.mono_ns) do continue
		if i in s.block_gap_mask {
			if s.block_gap_id[i] == block_id do continue
			total_need := gap_payload_len + len(payload)
			if !ipc.server_can_send_ctl(&c.srv, v.peer, total_need) {
				s.block_gap_id[i] = block_id
				continue
			}
			gw := codec.wire_writer(gap_buf[:])
			proto.enc_block_event(&gw, proto.Block_Event{session_id = s.id, block_id = s.block_gap_id[i], kind = .Gap})
			ipc.notify(&c.srv, v.peer, proto.MSG_BLOCK, codec.wire_bytes_written(&gw))
			s.block_gap_mask -= {i}
			s.block_gap_id[i] = 0
		}
		if !ipc.server_can_send_ctl(&c.srv, v.peer, len(payload)) {
			s.block_gap_mask += {i}
			s.block_gap_id[i] = block_id
			continue
		}
		ipc.notify(&c.srv, v.peer, proto.MSG_BLOCK, payload)
	}
}
