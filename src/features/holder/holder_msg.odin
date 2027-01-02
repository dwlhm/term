package feature_holder

// Messages from the core (catalog: packages/session_wire/msg.odin). A request
// that does not decode is hostile: the link is dropped.

import byte_ring "../../core/byte_ring"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import pty "../../../packages/pty"
import codec "../../../packages/ipc/codec"

// _core_message returns false for a malformed or unknown request.
_core_message :: proc(h: ^Holder, f: ipc.Link_Frame, now: i64) -> bool {
	switch f.kind {
	case proto.MSG_SPAWN:      return _on_spawn(h, f)
	case proto.MSG_INPUT:      if s := _session_find(h, f.channel); s != nil do _session_input(h, s, f.body)
	case proto.MSG_RESIZE:     return _on_resize(h, f)
	case proto.MSG_SIGNAL:     return _on_signal(h, f)
	case proto.MSG_RELEASE:    if s := _session_find(h, f.channel); s != nil do _session_forget(h, s)
	case proto.MSG_PROC_QUERY: _on_proc_query(h, f.channel)
	case proto.MSG_DRAIN:      h.draining = true
	case proto.MSG_GOODBYE:    return _on_goodbye(h, f.body, now)
	case:                    return false
	}
	return true
}

// _on_spawn is idempotent: a known id re-answers SPAWNED.
@(private = "file")
_on_spawn :: proc(h: ^Holder, f: ipc.Link_Frame) -> bool {
	m: proto.Spawn_Msg
	r := codec.wire_reader(f.body)
	proto.dec_spawn(&r, &m)
	if !codec.wr_done(&r) {
		_send_text(h, proto.MSG_SPAWN_FAILED, f.channel, "bad spawn request")
		return true
	}
	s := _session_find(h, f.channel)
	reason: string
	switch {
	case s != nil:
	case f.channel == 0: reason = "session id 0 is reserved"
	case h.draining:     reason = "holder is draining"
	case:                s, reason = _session_spawn(h, f.channel, &m)
	}
	if s == nil {
		_send_text(h, proto.MSG_SPAWN_FAILED, f.channel, reason)
		return true
	}
	buf: [12]u8
	w := codec.wire_writer(buf[:])
	codec.ww_u32(&w, u32(s.pid))
	codec.ww_u64(&w, u64(s.started_unix))
	_core_send(h, proto.MSG_SPAWNED, f.channel, codec.wire_bytes_written(&w))
	return true
}

@(private = "file")
_on_resize :: proc(h: ^Holder, f: ipc.Link_Frame) -> bool {
	r := codec.wire_reader(f.body)
	size := proto.dec_size(&r)
	if !codec.wr_done(&r) || size.cols == 0 || size.rows == 0 do return false
	if s := _session_find(h, f.channel); s != nil && !s.eof {
		s.size = size
		pty.set_size(s.master, size.cols, size.rows, size.xpixel, size.ypixel)
	}
	return true
}

// _on_signal never signals a reaped pid (it may belong to someone else now).
@(private = "file")
_on_signal :: proc(h: ^Holder, f: ipc.Link_Frame) -> bool {
	r := codec.wire_reader(f.body)
	sig := codec.wr_i32(&r)
	if !codec.wr_done(&r) || sig < 1 || sig > 64 do return false
	if s := _session_find(h, f.channel); s != nil && !s.reaped {
		_, _ = pty.signal_raw(pty.Pty{} if s.eof else s.master, &s.child, sig)
	}
	return true
}

@(private = "file")
_on_proc_query :: proc(h: ^Holder, id: u32) {
	if s := _session_find(h, id); s != nil do _send_proc_info(h, s)
}

// _session_sync_pgrp sends MSG_PROC_INFO before MSG_OUTPUT whenever the PTY's
// foreground process group changed (zero work when idle or unchanged).
_session_sync_pgrp :: proc(h: ^Holder, s: ^Session) {
	if s.eof do return
	pgid := pty.foreground_pgid(s.master)
	if pgid == 0 || pgid > u32(max(i32)) do return
	if i32(pgid) == s.last_pgid do return
	_send_proc_info(h, s)
}

@(private = "file")
_send_proc_info :: proc(h: ^Holder, s: ^Session) {
	name_buf: [256]u8
	cwd_buf: [1024]u8
	info: proto.Proc_Info_Msg
	if !s.eof {
		pgid, name, cwd := pty.foreground_info(s.master, name_buf[:], cwd_buf[:])
		if pgid <= u32(max(i32)) {
			info.pgid, info.name, info.cwd = i32(pgid), name, cwd
		}
	}
	s.last_pgid = info.pgid
	w := codec.wire_writer(h.msg_buf[:])
	proto.enc_proc_info(&w, info)
	_core_send(h, proto.MSG_PROC_INFO, s.id, codec.wire_bytes_written(&w))
}

// _on_goodbye: Handover keeps the sessions (tails cleared: the core saved an
// exact state), Shutdown hangs every session up and ends the holder.
@(private = "file")
_on_goodbye :: proc(h: ^Holder, payload: []u8, now: i64) -> bool {
	if len(payload) != 1 do return false
	switch proto.Goodbye(payload[0]) {
	case .Handover:
		for slot in h.live[:h.count] do byte_ring.ring_clear(&h.sessions[slot].tail)
		h.previous = PREVIOUS_HANDOVER
		_core_begin_close(h, now)
	case .Shutdown:
		_forget_all(h)
		_holder_finish(h, now)
	case:
		return false
	}
	return true
}

@(private = "file")
_send_text :: proc(h: ^Holder, kind: u8, channel: u32, text: string) {
	_core_send(h, kind, channel, transmute([]u8)text)
}
