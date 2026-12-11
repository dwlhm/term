package feature_session_core

// Automation leases (packages/headless/lease.odin keeps them): the core
// answers LEASE, LEASE_RELEASE and LEASE_MODE, sends the holder its events,
// and shows the holder in the session's row.

import "core:fmt"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"
import hl "../../../packages/headless"

// core_client_of: the Client_Id of the viewer on peer (hl.NO_CLIENT = none).
core_client_of :: proc(c: ^Core, peer: ipc.Peer) -> hl.Client_Id {
	v := core_viewer_of(c, peer)
	return v.client if v != nil else hl.NO_CLIENT
}

// CORE_LEASE_EVENT_BYTES_MAX: the typed bytes a LEASE_EVENT carries, leaving
// room in one answer for its other fields.
CORE_LEASE_EVENT_BYTES_MAX :: CORE_ANSWER_MAX - 64

// core_lease_fail answers FAIL Busy, naming the holder, when s is leased by
// another client than req's.
core_lease_fail :: proc(c: ^Core, s: ^Core_Session, req: ^ipc.Request) -> bool {
	if !hl.lease_blocks(s.sess, core_client_of(c, req.peer)) do return false
	core_viewer_fail(c, req, .Busy, fmt.tprintf("held by %s", hl.lease_owner_name(s.sess)))
	return true
}

core_viewer_lease :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Lease_Request
	if !ipc.request_decode(req, &m, proto.dec_lease_req) do return
	s := _target(c, req, m.id, true)
	if s == nil do return
	if err := hl.lease_acquire(s.sess, core_client_of(c, req.peer), m.owner); err != .None {
		_fail(c, req, err)
		return
	}
	core_broadcast_row(c, s)
	_ok(c, req)
}

core_viewer_lease_release :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Lease_Flag_Request
	if !ipc.request_decode(req, &m, proto.dec_lease_flag) do return
	s := _target(c, req, m.id, false)
	if s == nil do return
	clear(&c.to_pty)
	if err := hl.lease_release(s.sess, core_client_of(c, req.peer), m.on, &c.to_pty); err != .None {
		_fail(c, req, err)
		return
	}
	if len(c.to_pty) > 0 do core_holder_send(c, s.holder, proto.MSG_INPUT, s.id, c.to_pty[:])
	core_broadcast_row(c, s)
	_ok(c, req)
}

core_viewer_lease_mode :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Lease_Flag_Request
	if !ipc.request_decode(req, &m, proto.dec_lease_flag) do return
	s := _target(c, req, m.id, false)
	if s == nil do return
	if err := hl.lease_set_pass(s.sess, core_client_of(c, req.peer), m.on); err != .None {
		_fail(c, req, err)
		return
	}
	core_broadcast_row(c, s) // windows show that it waits for a person
	_ok(c, req)
}

// core_lease_human_input takes what a person typed into a leased session.
// true = held (the caller must not deliver it).
core_lease_human_input :: proc(c: ^Core, s: ^Core_Session, typed: []u8) -> bool {
	held, notice := hl.lease_human_input(s.sess, typed)
	_notify(c, notice)
	return held
}

// core_lease_takeover: a person confirmed taking the session back in a window.
core_lease_takeover :: proc(c: ^Core, s: ^Core_Session) {
	if _notify(c, hl.lease_takeover(s.sess)) do core_broadcast_row(c, s)
}

// core_lease_session_ended: the program exited or the session was removed.
core_lease_session_ended :: proc(c: ^Core, s: ^Core_Session, removed: bool) {
	if _notify(c, hl.lease_session_ended(s.sess, removed)) do core_broadcast_row(c, s)
}

// core_leases_client_gone ends the leases of a client that left.
core_leases_client_gone :: proc(c: ^Core, client: hl.Client_Id) {
	for &s in c.sessions {
		if s.used && hl.lease_client_gone(s.sess, client) do core_broadcast_row(c, &s)
	}
}

@(private = "file")
_fail :: proc(c: ^Core, req: ^ipc.Request, err: hl.Lease_Error) {
	switch err {
	case .None:
	case .Bad_Name:  core_viewer_fail(c, req, .Bad_Request, fmt.tprintf("a lease owner is 1 to %d bytes", proto.LEASE_OWNER_MAX))
	case .Busy:      core_viewer_fail(c, req, .Busy, "an automation holds this session")
	case .Not_Owner: core_viewer_fail(c, req, .Not_Found, "this connection holds no lease on the session")
	}
}

// _notify sends a lease event to the client it is for; true = there was one.
@(private = "file")
_notify :: proc(c: ^Core, notice: Maybe(hl.Lease_Notice)) -> bool {
	n := notice.? or_return
	for &v in c.viewers do if v.used && v.client == n.to {
		e := n.event
		e.bytes = e.bytes[:min(len(e.bytes), CORE_LEASE_EVENT_BYTES_MAX)]
		w := codec.wire_writer(c.msg)
		proto.enc_lease_event(&w, e)
		ipc.notify(&c.srv, v.peer, proto.MSG_LEASE_EVENT, codec.wire_bytes_written(&w))
		break
	}
	return true
}
