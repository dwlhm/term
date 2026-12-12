package feature_session_core

// The requests headless answers (packages/headless/request.odin): READ,
// SNAPSHOT, ELEMENTS, SEND, ACT, SETTLE, WATCH, the LEASE verbs, SESSION_SIGNAL
// and SESSION_SIZE. The core
// decodes each (the client's grant was checked on arrival), hands it to its
// hl.Engine, which keeps the sessions, under the request's ticket,
// and carries the engine's outputs: bytes to the holder, answers and lease
// events to clients.

import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"
import hl "../../../packages/headless"

// Core_Pending: the request an engine ticket answers.
Core_Pending :: struct {
	ticket: hl.Ticket, // hl.NO_TICKET = a free slot
	req:    ipc.Request,
}

// CORE_PENDING_MAX: every open wait, and the request being answered (an
// answer that comes at once is carried before the next request is read).
CORE_PENDING_MAX :: hl.WAITS_MAX + 1

// CORE_TAKE_BATCH: outputs taken from the engine at a time.
CORE_TAKE_BATCH :: 16

// core_engine_request decodes req for the engine and hands it over; false =
// not a kind the engine answers.
core_engine_request :: proc(c: ^Core, req: ^ipc.Request) -> bool {
	r: hl.Request
	ok: bool
	switch req.kind {
	case proto.MSG_READ:     ok = _decode(req, &r, proto.Read_Request, proto.dec_read_req)
	case proto.MSG_SNAPSHOT: ok = _decode(req, &r, proto.Snapshot_Request, proto.dec_snapshot_req)
	case proto.MSG_SEND:     ok = _decode(req, &r, proto.Send_Request, proto.dec_send_req)
	case proto.MSG_ACT:      ok = _decode(req, &r, proto.Act_Request, proto.dec_act)
	case proto.MSG_SETTLE:   ok = _decode(req, &r, proto.Settle_Request, proto.dec_settle_req)
	case proto.MSG_WATCH:    ok = _decode(req, &r, proto.Watch_Request, proto.dec_watch_req)
	case proto.MSG_LEASE:    ok = _decode(req, &r, proto.Lease_Request, proto.dec_lease_req)
	case proto.MSG_SESSION_SIGNAL: ok = _decode(req, &r, proto.Signal_Request, proto.dec_signal_req)
	case proto.MSG_SESSION_SIZE:   ok = _decode(req, &r, proto.Size_Request, proto.dec_size_req)
	case proto.MSG_LEASE_RELEASE, proto.MSG_LEASE_MODE:
		m: proto.Lease_Flag_Request
		ok = ipc.request_decode(req, &m, proto.dec_lease_flag)
		r = hl.Lease_Release_Request(m) if req.kind == proto.MSG_LEASE_RELEASE else hl.Request(hl.Lease_Mode_Request(m))
	case proto.MSG_ELEMENTS:
		id: u32
		ok = ipc.request_decode(req, &id, proto.dec_id)
		r = hl.Elements_Request{id}
	case:
		return false
	}
	if !ok do return true // answered Bad_Request by ipc.request_decode
	core_engine_input_room(c, hl.request_session(r))
	t := hl.engine_request(&c.engine, core_client_of(c, req.peer), r, c.clock.mono_ns)
	_keep(c, t, req^)
	core_engine_flush(c)
	return true
}

// core_engine_input_room tells the engine how much input session id's
// program can be given now (core_input_room), just before it decides.
core_engine_input_room :: proc(c: ^Core, id: u32) {
	if s := core_session_find(c, id); s != nil do hl.engine_set_input_room(&c.engine, id, core_input_room(c, s))
}

// _decode reads req's body as a T into r (false: it did not decode, and req
// was answered Bad_Request).
@(private = "file")
_decode :: proc(req: ^ipc.Request, r: ^hl.Request, $T: typeid, dec: proc(rd: ^codec.Wire_Reader) -> T) -> bool {
	m: T
	if !ipc.request_decode(req, &m, dec) do return false
	r^ = m
	return true
}

// core_engine_flush carries every output the engine made, in order.
core_engine_flush :: proc(c: ^Core) {
	batch: [CORE_TAKE_BATCH]hl.Output
	for {
		n := hl.engine_take(&c.engine, batch[:])
		if n == 0 do return
		for o in batch[:n] {
			switch x in o {
			case hl.To_Pty:
				if s := core_session_find(c, x.session); s != nil do core_holder_send(c, s.holder, proto.MSG_INPUT, s.id, x.bytes)
			case hl.Notice:
				_notify(c, x)
			case hl.Answer:
				_answer(c, x)
			case hl.Finish:
				core_state_finish(c, x)
			case hl.Block:
				core_block_send(c, x)
			case hl.Frame:
				core_attach_frame(c, x)
			case hl.Raw:
				core_attach_raw(c, x)
			case hl.Resize_Req:
				if s := core_session_find(c, x.session); s != nil do core_holder_resize(c, s, x.size)
			case hl.Signal_Req:
				if s := core_session_find(c, x.session); s != nil {
					b := _i32_bytes(x.signal)
					core_holder_send(c, s.holder, proto.MSG_SIGNAL, s.id, b[:])
				}
			case hl.Session_Changed:
				if s := core_session_find(c, x.session); s != nil do core_row_changed(c, s)
			}
		}
	}
}

// _answer sends an answer to the request it is for (none: its client went).
// A wait's result goes out only while the client may still observe the
// session (core_wait_allowed); a lease change shows in the session's row.
@(private = "file")
_answer :: proc(c: ^Core, a: hl.Answer) {
	p := _take(c, a.ticket)
	if p == nil do return
	req := p.req
	p^ = {}
	s := core_session_find(c, a.session)
	w := codec.wire_writer(c.msg)
	switch r in a.result {
	case hl.Fail:
		core_viewer_fail(c, &req, r.code, r.reason)
		return
	case hl.Done:
		if s != nil && _changes_lease(req.kind) do core_broadcast_row(c, s)
	case hl.Read_Text:
		ipc.reply(&c.srv, req, transmute([]u8)r.text)
		return
	case proto.Snapshot:
		proto.enc_snapshot(&w, r)
	case hl.Elements_Result:
		codec.ww_u32(&w, u32(len(r.elements)))
		for e in r.elements do proto.enc_element_report(&w, e)
	case hl.Act_Result:
		codec.ww_u32(&w, r.id)
		codec.ww_u64(&w, r.input_gen)
	case proto.Settle_Result:
		if s == nil || !core_wait_allowed(c, &req, .Observe, s) do return
		proto.enc_settle_result(&w, r)
	case proto.Watch_Result:
		if s == nil || !core_wait_allowed(c, &req, .Observe, s) do return
		proto.enc_watch_result(&w, r)
	}
	ipc.reply(&c.srv, req, codec.wire_bytes_written(&w))
}

@(private = "file")
_changes_lease :: proc(kind: u8) -> bool {
	return kind == proto.MSG_LEASE || kind == proto.MSG_LEASE_RELEASE || kind == proto.MSG_LEASE_MODE
}

// _notify sends a lease event to the client it is for.
@(private = "file")
_notify :: proc(c: ^Core, n: hl.Notice) {
	for &v in c.viewers do if v.used && v.client == n.to {
		w := codec.wire_writer(c.msg)
		proto.enc_lease_event(&w, n.event)
		ipc.notify(&c.srv, v.peer, proto.MSG_LEASE_EVENT, codec.wire_bytes_written(&w))
		return
	}
}

@(private = "file")
_keep :: proc(c: ^Core, t: hl.Ticket, req: ipc.Request) {
	for &p in c.pending do if p.ticket == hl.NO_TICKET {
		p = {ticket = t, req = req}
		return
	}
	panic("more requests open than CORE_PENDING_MAX")
}

@(private = "file")
_take :: proc(c: ^Core, t: hl.Ticket) -> ^Core_Pending {
	for &p in c.pending do if p.ticket == t do return &p
	return nil
}

// core_client_of: the Client_Id of the viewer on peer (hl.NO_CLIENT = none).
core_client_of :: proc(c: ^Core, peer: ipc.Peer) -> hl.Client_Id {
	v := core_viewer_of(c, peer)
	return v.client if v != nil else hl.NO_CLIENT
}

// core_engine_tick steps the engine at the round's time: due waits, then
// quiet shells settling to their prompt.
core_engine_tick :: proc(c: ^Core, now: i64) {
	_ = hl.engine_tick(&c.engine, now)
	core_engine_flush(c)
}

// core_engine_client_gone drops a client's waits and the requests they
// answer, and ends its leases.
core_engine_client_gone :: proc(c: ^Core, peer: ipc.Peer, client: hl.Client_Id) {
	leased: [CORE_MAX_SESSIONS]bool // the sessions client holds: their rows change
	for &s, i in c.sessions do leased[i] = s.used && hl.lease_held(s.sess) && !hl.lease_blocks(s.sess, client)
	_ = hl.engine_client_gone(&c.engine, client)
	for &p in c.pending do if p.ticket != hl.NO_TICKET && p.req.peer == peer do p = {}
	for &s, i in c.sessions do if leased[i] do core_broadcast_row(c, &s)
}

// core_lease_human_input takes what a person typed into a leased session.
// true = held (the caller must not deliver it).
core_lease_human_input :: proc(c: ^Core, s: ^Core_Session, typed: []u8) -> bool {
	held := hl.engine_human_input(&c.engine, s.id, typed)
	core_engine_flush(c)
	return held
}
