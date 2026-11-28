package feature_session_core

// Grants (D15, D21): what each connection may do. The built-in local
// transport gives a client of the same uid everything (ss.GRANT_LOCAL); a
// connection may narrow its own grant (MSG_NARROW), never widen it. Every
// request passes core_viewer_allowed before it is handled; session rows reach
// only the clients whose grant covers the session.

import "core:fmt"
import "core:unicode/utf8"
import ss "../../../packages/state_sync"
import proto "../session_proto"
import ipc "../../platform/ipc"

// Principal: who a client is, as a transport named it (opaque to the core);
// a session belongs to the principal of the client that created it.
Principal :: struct {
	buf: [proto.NARROW_PRINCIPAL_MAX]u8,
	len: u8,
}

CORE_PRINCIPAL_LOCAL :: "local"

principal_of :: proc(name: string) -> (p: Principal) {
	p.len = u8(copy(p.buf[:], name))
	return
}

principal_text :: proc(p: ^Principal) -> string { return string(p.buf[:p.len]) }

// core_viewer_allowed: false = req was refused (Forbidden) for the grant of
// the client that sent it.
core_viewer_allowed :: proc(c: ^Core, req: ^ipc.Request) -> bool {
	action, scoped, gated := _action_of(req.kind)
	if !gated do return true
	v := core_viewer_of(c, req.peer)
	if v == nil do return false
	id: u32
	owned := false
	if scoped {
		r := ipc.request_peek(req)
		id = ipc.wr_u32(&r)
		if s := core_session_find(c, id); s != nil do owned = principal_text(&s.owner) == principal_text(&v.principal)
	}
	if ok, _ := ss.grant_allows(v.grant, action, id, owned, _now_unix()); ok do return true
	what := fmt.tprintf(" session %d", id) if scoped else ""
	core_viewer_fail(c, req, .Forbidden, fmt.tprintf("this client may not %v%s", action, what))
	return false
}

// core_viewer_may_read: v's grant covers session id (its rows, its events).
core_viewer_may_read :: proc(v: ^Core_Viewer, id: u32) -> bool {
	ok, _ := ss.grant_allows(v.grant, .Read, id, false, _now_unix())
	return ok
}

// core_notify_session sends a notice about session id to every client whose
// grant covers it.
core_notify_session :: proc(c: ^Core, id: u32, kind: u8, payload: []u8) {
	for &v in c.viewers do if v.used && core_viewer_may_read(&v, id) do ipc.notify(&c.srv, v.peer, kind, payload)
}

// core_viewer_narrow answers MSG_NARROW: the client keeps only what it asks
// for, if that is within what it had, and acts as the principal it names
// (only while it still has the local grant: a transport's opener naming the
// connection it hands to an adapter).
core_viewer_narrow :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Narrow_Request
	if !ipc.request_decode(req, &m, proto.dec_narrow) do return
	v := core_viewer_of(c, req.peer)
	if v == nil do return
	want := ss.Grant{mode = .Control if m.control else .Observe, create = m.create, all_sessions = m.all_sessions, sessions = m.sessions, expires_unix = m.expires_unix}
	if !ss.grant_within(want, v.grant) {
		core_viewer_fail(c, req, .Forbidden, "a client may only narrow its grant")
		return
	}
	if len(m.principal) > 0 {
		if !v.grant.local {
			core_viewer_fail(c, req, .Forbidden, "only a client with the local grant names a principal")
			return
		}
		if problem := _principal_problem(m.principal); problem != "" {
			core_viewer_fail(c, req, .Bad_Request, problem)
			return
		}
		v.principal = principal_of(m.principal)
	}
	n := copy(v.scope[:], m.sessions)
	want.sessions = v.scope[:n]
	v.grant = want
	ipc.reply(&c.srv, req^)
}

@(private = "file")
_principal_problem :: proc(name: string) -> string {
	if len(name) > proto.NARROW_PRINCIPAL_MAX do return fmt.tprintf("a principal is at most %d bytes", proto.NARROW_PRINCIPAL_MAX)
	if name == CORE_PRINCIPAL_LOCAL do return "the principal \"local\" belongs to the local transport"
	if !utf8.valid_string(name) do return "a principal is UTF-8 text"
	for r in name do if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) do return "a principal has no control characters"
	return ""
}

// _action_of: what a request does (gated = false: anyone may send it;
// scoped = its body starts with the session it acts on).
@(private = "file")
_action_of :: proc(kind: u8) -> (action: ss.Action, scoped, gated: bool) {
	switch kind {
	case proto.MSG_CREATE:   return .Create, false, true
	case proto.MSG_SHUTDOWN: return .Shutdown, false, true
	case proto.MSG_CLIENTS, proto.MSG_CLIENT_KICK, proto.MSG_CLIENT_DETACH:
		return .Manage, false, true
	case proto.MSG_KILL:     return .Kill, true, true
	case proto.MSG_ATTACH, proto.MSG_OBSERVE, proto.MSG_READ, proto.MSG_WATCH, proto.MSG_SNAPSHOT, proto.MSG_SETTLE, proto.MSG_ELEMENTS, proto.MSG_QUEUE_LIST, proto.MSG_QUEUE_SHOW, proto.MSG_QUEUE_WAIT:
		return .Read, true, true
	case proto.MSG_SEND, proto.MSG_SESSION_SIGNAL, proto.MSG_ACT, proto.MSG_TELL, proto.MSG_QUEUE_CLAIM, proto.MSG_QUEUE_RELEASE, proto.MSG_QUEUE_SET, proto.MSG_QUEUE_UNCLAIM_WAIT:
		return .Input, true, true
	case proto.MSG_SESSION_SIZE:
		return .Resize, true, true
	case proto.MSG_LEASE, proto.MSG_LEASE_RELEASE, proto.MSG_LEASE_MODE:
		return .Lease, true, true
	}
	return {}, false, false // LIST is filtered, NARROW only narrows
}
