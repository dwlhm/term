package feature_session_core

import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import grid "../../../packages/vt/grid"
import hl "../../../packages/headless"
import codec "../../../packages/ipc/codec"

core_block_emit :: proc(c: ^Core, s: ^Core_Session, ev: proto.Block_Event, b: ^Core_Block = nil) {
	w := codec.wire_writer(c.msg)
	if b != nil {
		proto.enc_block_event_header(&w, ev, len(b.spans))
		for span in b.spans {
			line := string(b.text[span.start : span.start + span.len])
			codec.ww_str(&w, line)
		}
	} else {
		proto.enc_block_event(&w, ev)
	}
	ensure(w.ok, "a block event fits CORE_ANSWER_MAX: the BLOCK_CAP_* bounds guarantee it")
	payload := codec.wire_bytes_written(&w)
	_emit_to_subscribers(c, s, ev.block_id, payload)
}

core_block_emit_partial :: proc(c: ^Core, s: ^Core_Session, open_tail: bool) {
	b := &s.block
	ev := proto.Block_Event{
		session_id = s.id,
		block_id   = b.id,
		kind       = .Partial,
		source     = b.source,
		command    = string(b.cmd_buf[:b.cmd_len]),
		cwd        = string(b.cwd_buf[:b.cwd_len]),
		started_ns = b.started_ns,
		ended_ns   = c.clock.mono_ns,
		cont_head  = b.cont_head,
		cont_tail  = open_tail,
	}
	core_block_emit(c, s, ev, b)
	b.cont_head = open_tail
	clear(&b.text)
	clear(&b.spans)
	clear(&b.curr_line)
}

core_block_finish :: proc(c: ^Core, s: ^Core_Session, step: hl.State_Step) {
	b := &s.block
	if !b.active do return
	if !b.alt {
		_gather_remaining_rows(c, s)
	}
	ev := proto.Block_Event{
		session_id    = s.id,
		block_id      = b.id,
		kind          = .Complete,
		source        = b.source,
		command       = string(b.cmd_buf[:b.cmd_len]),
		has_exit_code = step.has_code,
		exit_code     = step.finish_code,
		status        = wire_finish(step.finish_status),
		cwd           = string(b.cwd_buf[:b.cwd_len]),
		started_ns    = b.started_ns,
		ended_ns      = c.clock.mono_ns,
		alt           = b.alt,
		cont_head     = b.cont_head,
	}
	if b.alt {
		core_block_emit(c, s, ev, nil)
	} else {
		core_block_emit(c, s, ev, b)
	}
	core_block_reset_buffers(b)
	b.active = false
	b.alt = false
	b.cont_head = false
	b.cmd_len = 0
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

@(private = "file")
_gather_remaining_rows :: proc(c: ^Core, s: ^Core_Session) {
	b := &s.block
	g := &s.sess.term.grid
	p := &s.sess.term.parser
	from_r := clamp(int(b.cmd_start_line - g.scrolled), 0, g.row_count)
	to_r := p.cursor.row + (1 if p.cursor.col > 0 else 0)
	if p.cmd_out.ended {
		to_r = int(p.cmd_out.end - g.scrolled) + (1 if p.cmd_out.end_col > 0 else 0)
	}
	to_r = clamp(to_r, from_r, g.row_count)
	for r in from_r..<to_r {
		row := grid.grid_get_row(g, r)
		if row == nil do continue
		from_col := b.cmd_start_col if (g.scrolled + i64(r)) == b.cmd_start_line else 0
		end_col := -1
		if p.cmd_out.ended && r == int(p.cmd_out.end - g.scrolled) && p.cmd_out.end_col > 0 {
			end_col = p.cmd_out.end_col
		} else if r == p.cursor.row && p.cursor.col > 0 {
			end_col = p.cursor.col
		}
		core_block_append_row_cells(c, s, row, from_col, end_col)
	}
	if len(b.curr_line) > 0 {
		core_block_commit_line(c, s)
	}
}
