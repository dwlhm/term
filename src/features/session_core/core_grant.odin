package feature_session_core

// Grants (D15, D21): what each connection may do. The built-in local
// transport gives a client of the same uid everything (CORE_CONTRACT_LOCAL); a
// connection may narrow its own grant (MSG_NARROW), never widen it. Every
// request passes core_viewer_allowed before it is handled; session rows reach
// only the clients whose grant covers the session.

import "core:fmt"
import "core:time"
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

CORE_CONTRACT_LOCAL :: proto.Contract{
	spawn   = {omitted = false, rule = {max = {present = true, limit = max(u32)}, expiry = {use_limit = .Unlimited, local_only = true}}},
	observe = {omitted = false, rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}}},
	act     = {omitted = false, rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}}},
	kill    = {omitted = false, rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}}},
	shape   = {omitted = false, rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}}},
	message = {omitted = false, rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}}},
}

principal_of :: proc(name: string) -> (p: Principal) {
	p.len = u8(copy(p.buf[:], name))
	return
}

principal_text :: proc(p: ^Principal) -> string { return string(p.buf[:p.len]) }

// core_viewer_guest_req builds a Guest_Req populated with viewer's used counts and use state.
core_viewer_guest_req :: proc(v: ^Core_Viewer, cls: proto.Grant_Class, id: u32, owned := false, name := "", override_used: Maybe(u32) = nil, override_use: Maybe(proto.Use_Req) = nil) -> proto.Guest_Req {
	used := override_used.? or_else v.used_counts[cls]
	use := override_use.? or_else (.First if used == 0 else .Subsequent)
	now := time.Duration(_now() - v.granted_at)
	return {cls = cls, target_own = owned, session_id = id, session_name = name, used = used, now = now, use = use}
}

// core_viewer_allowed: false = req was refused (Forbidden) for the grant of
// the client that sent it.
core_viewer_allowed :: proc(c: ^Core, req: ^ipc.Request) -> bool {
	cls, scoped, gated, ok := _action_of(req.kind)
	if !gated do return true
	v := core_viewer_of(c, req.peer)
	if v == nil do return false
	cid := core_client_id(v.peer)
	princ := principal_text(&v.principal)
	if !ok {
		if v.guest_kind == .Local && v.grant.local && princ == CORE_PRINCIPAL_LOCAL do return true
		reason := "this request is reserved for the local owner"
		core_audit(c, {event = "deny", client = cid, principal = princ, kind = req.kind, reason = reason})
		core_viewer_fail(c, req, .Forbidden, reason)
		return false
	}
	id, owned, name := _resolve_target(c, v, req, scoped)
	greq := core_viewer_guest_req(v, cls, id, owned, name)
	if proto.contract_allows(v.contract, greq, v.guest_kind) {
		v.used_counts[cls] += 1
		return true
	}
	cls_str := proto.GRANT_CLASSES[cls]
	what := fmt.tprintf(" session %d", id) if scoped else ""
	reason := fmt.tprintf("this client may not %s%s", cls_str, what)
	core_audit(c, {event = "deny", client = cid, principal = princ, kind = req.kind, class = cls_str, session = id if scoped else 0, reason = reason})
	core_viewer_fail(c, req, .Forbidden, reason)
	return false
}

// core_viewer_may_read: v's grant covers session id (its rows, its events).
core_viewer_may_read :: proc(v: ^Core_Viewer, id: u32, owned := false, name := "") -> bool {
	return core_viewer_allows(v, .Observe, id, owned, name)
}

// core_viewer_allows checks whether v's contract allows class cls on target session.
core_viewer_allows :: proc(v: ^Core_Viewer, cls: proto.Grant_Class, id: u32, owned := false, name := "") -> bool {
	greq := core_viewer_guest_req(v, cls, id, owned, name)
	return proto.contract_allows(v.contract, greq, v.guest_kind)
}

// core_attach_allows: checks whether an attach channel's peer is permitted cls on session s.
core_attach_allows :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, cls: proto.Grant_Class) -> bool {
	v := core_viewer_of(c, a.peer)
	if v == nil do return false
	owned := principal_text(&s.owner) == principal_text(&v.principal)
	req: proto.Guest_Req
	if cls in a.used_classes {
		req = core_viewer_guest_req(v, cls, s.id, owned, core_session_name(s), a.used_counts[cls], .First)
	} else {
		req = core_viewer_guest_req(v, cls, s.id, owned, core_session_name(s))
	}
	if !proto.contract_allows(v.contract, req, v.guest_kind) do return false
	if cls not_in a.used_classes {
		a.used_classes += {cls}
		a.used_counts[cls] = v.used_counts[cls]
		v.used_counts[cls] += 1
	}
	return true
}

// core_notify_session sends a notice about session id to every client whose
// grant covers it.
core_notify_session :: proc(c: ^Core, id: u32, kind: u8, payload: []u8) {
	s := core_session_find(c, id)
	for &v in c.viewers {
		if !v.used do continue
		owned := s != nil && principal_text(&s.owner) == principal_text(&v.principal)
		if core_viewer_may_read(&v, id, owned) do ipc.notify(&c.srv, v.peer, kind, payload)
	}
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
	cid := core_client_id(v.peer)
	princ := principal_text(&v.principal)
	dur: time.Duration
	if m.expires_unix > 0 {
		rem := m.expires_unix - _now_unix()
		if rem <= 0 {
			core_viewer_fail(c, req, .Bad_Request, "already expired")
			return
		}
		dur = time.Duration(rem * i64(time.Second))
	}
	want := ss.Grant{mode = .Control if m.control else .Observe, create = m.create, all_sessions = m.all_sessions, sessions = m.sessions, expires_unix = m.expires_unix}
	if !ss.grant_within(want, v.grant) {
		reason := "a client may only narrow its grant"
		core_audit(c, {event = "deny", client = cid, principal = princ, kind = req.kind, reason = reason})
		core_viewer_fail(c, req, .Forbidden, reason)
		return
	}
	if len(m.principal) > 0 {
		if !v.grant.local {
			reason := "only a client with the local grant names a principal"
			core_audit(c, {event = "deny", client = cid, principal = princ, kind = req.kind, reason = reason})
			core_viewer_fail(c, req, .Forbidden, reason)
			return
		}
		if problem := _principal_problem(m.principal); problem != "" {
			core_viewer_fail(c, req, .Bad_Request, problem)
			return
		}
		v.principal = principal_of(m.principal)
	}
	_apply_narrow_contract(v, &m, want, dur)
	core_audit(c, {event = "narrow", client = cid, principal = principal_text(&v.principal), kind = req.kind})
	ipc.reply(&c.srv, req^)
}

@(private = "file")
_apply_narrow_contract :: proc(v: ^Core_Viewer, m: ^proto.Narrow_Request, want: ss.Grant, dur: time.Duration) {
	n := copy(v.scope[:], m.sessions)
	for id, i in v.scope[:n] do v.targets[i] = {id = id}
	sf_kind: proto.Sessions_Kind = .Any if m.all_sessions else .List
	sf := proto.Sessions_Field{kind = sf_kind, targets = v.targets[:n]}
	sf_kill := sf
	if m.all_sessions && (len(m.principal) > 0 || !v.grant.local) {
		sf_kill.kind = .Own
	}
	exp := proto.Expiry_Field{use_limit = .Unlimited, duration = dur, local_only = true}
	c: proto.Contract
	if m.create do c.spawn = {omitted = false, rule = {max = {present = true, limit = max(u32)}, expiry = exp}}
	c.observe = {omitted = false, rule = {sessions = sf, expiry = exp}}
	if m.control {
		c.act = {omitted = false, rule = {sessions = sf, expiry = exp}}
		c.shape = {omitted = false, rule = {sessions = sf, expiry = exp}}
		c.message = {omitted = false, rule = {sessions = sf, expiry = exp}}
		c.kill = {omitted = false, rule = {sessions = sf_kill, expiry = exp}}
	}
	v.contract = c
	v.granted_at = _now()
	w := want
	if len(m.principal) > 0 do w.local = false
	w.sessions = v.scope[:n]
	v.grant = w
}

@(private = "file")
_resolve_target :: proc(c: ^Core, v: ^Core_Viewer, req: ^ipc.Request, scoped: bool) -> (id: u32, owned: bool, name: string) {
	if !scoped do return 0, false, ""
	r := ipc.request_peek(req)
	id = ipc.wr_u32(&r)
	if s := core_session_find(c, id); s != nil {
		owned = principal_text(&s.owner) == principal_text(&v.principal)
	}
	return
}

@(private = "file")
_principal_problem :: proc(name: string) -> string {
	if len(name) > proto.NARROW_PRINCIPAL_MAX do return fmt.tprintf("a principal is at most %d bytes", proto.NARROW_PRINCIPAL_MAX)
	if name == CORE_PRINCIPAL_LOCAL do return "the principal \"local\" belongs to the local transport"
	if !utf8.valid_string(name) do return "a principal is UTF-8 text"
	for r in name do if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) do return "a principal has no control characters"
	return ""
}

@(rodata)
CORE_UNGATED_REQUESTS := [?]u8{proto.MSG_LIST, proto.MSG_NARROW}

// _action_of: what a request does (gated = false: anyone may send it;
// scoped = its body starts with the session it acts on).
// Shutdown and Manage are local-owner-only primitives (not guest classes).
// Default is gated and Forbidden (!ok) for unknown requests.
_action_of :: proc(kind: u8) -> (cls: proto.Grant_Class, scoped, gated, ok: bool) {
	for u in CORE_UNGATED_REQUESTS do if kind == u do return .Spawn, false, false, true
	switch kind {
	case proto.MSG_CREATE:
		return .Spawn, false, true, true
	case proto.MSG_SHUTDOWN, proto.MSG_CLIENTS, proto.MSG_CLIENT_KICK, proto.MSG_CLIENT_DETACH, proto.MSG_CLIENT_REVOKE:
		return .Spawn, false, true, false
	case proto.MSG_KILL:
		return .Kill, true, true, true
	case proto.MSG_SESSION_SIZE:
		return .Shape, true, true, true
	case proto.MSG_ATTACH, proto.MSG_OBSERVE, proto.MSG_READ, proto.MSG_WATCH, proto.MSG_SNAPSHOT, proto.MSG_SETTLE, proto.MSG_ELEMENTS, proto.MSG_QUEUE_LIST, proto.MSG_QUEUE_SHOW, proto.MSG_QUEUE_WAIT, proto.MSG_BLOCK_SUB:
		return .Observe, true, true, true
	case proto.MSG_SEND, proto.MSG_SESSION_SIGNAL, proto.MSG_ACT, proto.MSG_LEASE, proto.MSG_LEASE_RELEASE, proto.MSG_LEASE_MODE:
		return .Act, true, true, true
	case proto.MSG_TELL, proto.MSG_QUEUE_CLAIM, proto.MSG_QUEUE_RELEASE, proto.MSG_QUEUE_SET, proto.MSG_QUEUE_UNCLAIM_WAIT:
		return .Message, true, true, true
	}
	return .Spawn, false, true, false
}
