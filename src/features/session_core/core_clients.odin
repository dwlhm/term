package feature_session_core

// `term client ls / kick / detach` (D21): the clients of this core, seen and
// managed from the local transport only (Action.Manage).

import "core:time"
import proto "../session_proto"
import ipc "../../platform/ipc"

// core_client_id: a client's id while it stays connected (its slot and generation).
core_client_id :: proc(p: ipc.Peer) -> u32 { return u32(p.slot) << 16 | u32(p.gen) }

@(private = "file")
_client_by_id :: proc(c: ^Core, id: u32) -> ^Core_Viewer {
	for &v in c.viewers do if v.used && core_client_id(v.peer) == id do return &v
	return nil
}

core_viewer_clients :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Empty_Request
	if !ipc.request_decode(req, &m, proto.dec_empty) do return
	w := ipc.wire_writer(c.msg)
	n := 0
	for &v in c.viewers do if v.used do n += 1
	ipc.ww_u32(&w, u32(n))
	for &v in c.viewers do if v.used do proto.enc_client_row(&w, _row(c, &v))
	if w.ok do ipc.reply(&c.srv, req^, ipc.wire_bytes_written(&w))
	else do core_viewer_fail(c, req, .Busy, "the client rows do not fit in one answer")
}

@(private = "file")
_row :: proc(c: ^Core, v: ^Core_Viewer) -> proto.Client_Row {
	attaches := make([dynamic]proto.Client_Attach, 0, 4, context.temp_allocator)
	for &s in c.sessions do if s.used {
		for &a in s.attaches do if a.used && a.peer == v.peer {
			append(&attaches, proto.Client_Attach{session = s.id, observe = a.observe, frames = a.sync != nil})
		}
	}
	return {
		id = core_client_id(v.peer), role = v.role, control = v.grant.mode == .Control, local = v.grant.local,
		principal = principal_text(&v.principal), idle_s = u32(max(_now() - v.active_ns, 0) / i64(time.Second)),
		attaches = attaches[:],
	}
}

// core_viewer_client_kick drops a client; its attaches end with it.
core_viewer_client_kick :: proc(c: ^Core, req: ^ipc.Request) {
	id: u32
	if !ipc.request_decode(req, &id, proto.dec_id) do return
	v := _client_by_id(c, id)
	if v == nil {
		core_viewer_fail(c, req, .Not_Found, "no such client")
		return
	}
	caller := core_viewer_of(c, req.peer)
	cid := core_client_id(req.peer)
	caller_p := principal_text(&caller.principal) if caller != nil else ""
	core_audit(c, {event = "kick", client = cid, principal = caller_p, kind = req.kind, target = id})
	peer := v.peer
	ipc.reply(&c.srv, req^) // first: the client may be the one asking
	ipc.server_disconnect(&c.srv, peer)
}

// core_viewer_client_detach ends a client's attaches (to one session, or all);
// the client stays connected.
core_viewer_client_detach :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Client_Detach_Request
	if !ipc.request_decode(req, &m, proto.dec_client_detach) do return
	v := _client_by_id(c, m.client)
	if v == nil {
		core_viewer_fail(c, req, .Not_Found, "no such client")
		return
	}
	caller := core_viewer_of(c, req.peer)
	cid := core_client_id(req.peer)
	caller_p := principal_text(&caller.principal) if caller != nil else ""
	core_audit(c, {event = "detach", client = cid, principal = caller_p, kind = req.kind, session = m.session, target = m.client})
	for &s in c.sessions do if s.used && (m.session == 0 || s.id == m.session) {
		for &a in s.attaches do if a.used && a.peer == v.peer do core_detach(c, &s, &a, true)
	}
	ipc.reply(&c.srv, req^)
}

// core_viewer_client_revoke takes a client's grant away at once (G-L4): every
// class is omitted, the local grant is gone, so its next gated request is
// Forbidden and MSG_NARROW has nothing to widen from. Its attaches end; the
// client stays connected.
core_viewer_client_revoke :: proc(c: ^Core, req: ^ipc.Request) {
	id: u32
	if !ipc.request_decode(req, &id, proto.dec_id) do return
	v := _client_by_id(c, id)
	if v == nil {
		core_viewer_fail(c, req, .Not_Found, "no such client")
		return
	}
	caller := core_viewer_of(c, req.peer)
	cid := core_client_id(req.peer)
	caller_p := principal_text(&caller.principal) if caller != nil else ""
	core_audit(c, {event = "revoke", client = cid, principal = caller_p, kind = req.kind, target = id})
	none := proto.Contract{}
	none.spawn = {omitted = true}
	none.observe = {omitted = true}
	none.act = {omitted = true}
	none.kill = {omitted = true}
	none.shape = {omitted = true}
	none.message = {omitted = true}
	v.contract = none
	v.grant = {}
	ipc.reply(&c.srv, req^) // first: the client may be the one asking
	for &s in c.sessions do if s.used {
		for &a in s.attaches do if a.used && a.peer == v.peer do core_detach(c, &s, &a, true)
	}
}
