package feature_session_core

// Grants (D15, D21): what each connection may do. The built-in local
// transport gives a client of the same uid everything (CORE_CONTRACT_LOCAL,
// without local_only: that flag only limits the grants it derives); a
// connection may narrow its own grant (MSG_NARROW), never widen it. Every
// request passes core_viewer_allowed before it is handled; session rows reach
// only the clients whose grant covers the session.

import "core:fmt"
import "core:time"
import "core:unicode/utf8"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

// Principal: who a client is, as a transport named it (opaque to the core);
// a session belongs to the principal of the client that created it.
Principal :: struct {
	buf: [proto.NARROW_PRINCIPAL_MAX]u8,
	len: u8,
}

CORE_PRINCIPAL_LOCAL :: "local"

CORE_CONTRACT_LOCAL :: proto.Contract{
	spawn   = {omitted = false, rule = {max = {present = true, limit = max(u32)}, expiry = {use_limit = .Unlimited}}},
	observe = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited}}},
	act     = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited}}},
	kill    = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited}}},
	shape   = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited}}},
}

CORE_CONTRACT_NONE :: proto.Contract{
	spawn   = {omitted = true},
	observe = {omitted = true},
	act     = {omitted = true},
	kill    = {omitted = true},
	shape   = {omitted = true},
}

principal_of :: proc(name: string) -> (p: Principal) {
	p.len = u8(copy(p.buf[:], name))
	return
}

principal_text :: proc(p: ^Principal) -> string { return string(p.buf[:p.len]) }

// core_principal_uses_get returns the shared use-counter slot for named
// principal name, creating one if needed (reclaiming an idle slot with zero
// live viewers/sessions/confinements if full); nil = all slots actively used.
core_principal_uses_get :: proc(c: ^Core, name: string) -> ^Core_Principal_Uses {
	if c == nil || name == "" || name == CORE_PRINCIPAL_LOCAL do return nil
	free_slot := -1
	for &p, i in c.principal_uses {
		if p.used && principal_text(&p.name) == name do return &p
		if !p.used && free_slot < 0 do free_slot = i
	}
	if free_slot < 0 {
		for &p, i in c.principal_uses {
			if !_principal_is_active(c, principal_text(&p.name)) {
				free_slot = i
				break
			}
		}
	}
	if free_slot < 0 do return nil
	slot := &c.principal_uses[free_slot]
	slot^ = {used = true, name = principal_of(name)}
	return slot
}

@(private = "file")
_principal_is_active :: proc(c: ^Core, name: string) -> bool {
	for &v in c.viewers do if v.used && principal_text(&v.principal) == name do return true
	for &s in c.sessions do if s.used && principal_text(&s.owner) == name do return true
	for &g in c.confines.items do if g.used && principal_text(&g.name) == name do return true
	return false
}

// core_viewer_uses: the use counts v's grant spends. Connections joined
// through one confinement share its uses; connections narrowed to the same
// named principal share that principal's uses (so opening a second connection
// cannot reset max/once limits); anonymous local connections use their own.
core_viewer_uses :: proc(v: ^Core_Viewer) -> ^[proto.Grant_Class]u32 {
	if g := v.confine_ref; v.confine != 0 && g != nil && g.used && g.id == v.confine do return &g.used_counts
	if pu := v.principal_uses; pu != nil && pu.used do return &pu.used_counts
	return &v.used_counts
}

// core_viewer_spend counts one use of cls by v, its confinement (and every
// confinement above that) or its named principal.
core_viewer_spend :: proc(c: ^Core, v: ^Core_Viewer, cls: proto.Grant_Class) {
	if uses := core_viewer_uses(v); uses != &v.used_counts {
		uses[cls] += 1
		if v.confine != 0 do core_confine_chain_spend(&c.confines, v.confine_ref, cls)
	}
	v.used_counts[cls] += 1
}

// _chain_allows: the confinements above v's have room for one more use of cls.
@(private = "file")
_chain_allows :: proc(c: ^Core, v: ^Core_Viewer, cls: proto.Grant_Class) -> bool {
	if v.confine == 0 || v.confine_ref == nil || !v.confine_ref.used || v.confine_ref.id != v.confine do return true
	return core_confine_chain_allows(&c.confines, v.confine_ref, cls)
}

// core_viewer_guest_req builds a Guest_Req populated with viewer's used counts and use state, at now_ns.
core_viewer_guest_req :: proc(v: ^Core_Viewer, now_ns: i64, cls: proto.Grant_Class, id: u32, owned := false, name := "", override_used: Maybe(u32) = nil, override_use: Maybe(proto.Use_Req) = nil) -> proto.Guest_Req {
	used := override_used.? or_else core_viewer_uses(v)[cls]
	use := override_use.? or_else (.First if used == 0 else .Subsequent)
	now := time.Duration(now_ns - v.granted_at)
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
		if v.guest_kind == .Local && v.local && princ == CORE_PRINCIPAL_LOCAL do return true
		reason := "this request is reserved for the local owner"
		core_audit(c, {event = "deny", client = cid, principal = princ, kind = req.kind, reason = reason})
		core_viewer_fail(c, req, .Forbidden, reason)
		return false
	}
	id, owned, name := _resolve_target(c, v, req, scoped)
	greq := core_viewer_guest_req(v, c.clock.mono_ns, cls, id, owned, name)
	if proto.contract_allows(v.contract, greq, v.guest_kind) && _chain_allows(c, v, cls) {
		core_viewer_spend(c, v, cls)
		if v.confine != 0 || v.principal_uses != nil do c.state_dirty = true // shared uses are kept
		return true
	}
	cls_str := proto.GRANT_CLASSES[cls]
	what := fmt.tprintf(" session %d", id) if scoped else ""
	reason := fmt.tprintf("this client may not %s%s", cls_str, what)
	core_audit(c, {event = "deny", client = cid, principal = princ, kind = req.kind, class = cls_str, session = id if scoped else 0, reason = reason})
	core_viewer_fail(c, req, .Forbidden, reason)
	return false
}

// core_viewer_owns: s belongs to v's principal.
core_viewer_owns :: proc(v: ^Core_Viewer, s: ^Core_Session) -> bool {
	return principal_text(&s.owner) == principal_text(&v.principal)
}

// core_viewer_may_read: v's grant covers session s (its rows, its events) at now_ns.
core_viewer_may_read :: proc(v: ^Core_Viewer, s: ^Core_Session, now_ns: i64) -> bool {
	return core_viewer_allows(v, .Observe, s, now_ns)
}

// core_viewer_allows checks whether v's contract allows class cls on session
// s at now_ns, matched as a grant names it: by id, by name, or as v's
// principal's own.
core_viewer_allows :: proc(v: ^Core_Viewer, cls: proto.Grant_Class, s: ^Core_Session, now_ns: i64) -> bool {
	greq := core_viewer_guest_req(v, now_ns, cls, s.id, core_viewer_owns(v, s), core_session_name(s))
	return proto.contract_allows(v.contract, greq, v.guest_kind)
}

// core_attach_allows: checks whether an attach channel's peer is permitted cls on session s.
core_attach_allows :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, cls: proto.Grant_Class) -> bool {
	v := core_viewer_of(c, a.peer)
	if v == nil do return false
	owned := core_viewer_owns(v, s)
	req: proto.Guest_Req
	if cls in a.used_classes {
		req = core_viewer_guest_req(v, c.clock.mono_ns, cls, s.id, owned, core_session_name(s), a.used_counts[cls], .First)
	} else {
		req = core_viewer_guest_req(v, c.clock.mono_ns, cls, s.id, owned, core_session_name(s))
	}
	if !proto.contract_allows(v.contract, req, v.guest_kind) do return false
	if cls not_in a.used_classes {
		if !_chain_allows(c, v, cls) do return false
		a.used_classes += {cls}
		a.used_counts[cls] = core_viewer_uses(v)[cls]
		core_viewer_spend(c, v, cls)
		if v.confine != 0 || v.principal_uses != nil do c.state_dirty = true
	}
	return true
}

// core_wait_allowed: the client whose req waited may still use cls on s,
// checked as the one use req was admitted as; else req is answered Forbidden
// (a narrow, a revoke or an expiry while it waited ends it).
core_wait_allowed :: proc(c: ^Core, req: ^ipc.Request, cls: proto.Grant_Class, s: ^Core_Session) -> bool {
	if v := core_viewer_of(c, req.peer); v != nil {
		greq := core_viewer_guest_req(v, c.clock.mono_ns, cls, s.id, core_viewer_owns(v, s), core_session_name(s), max(core_viewer_uses(v)[cls], 1) - 1, .First)
		if proto.contract_allows(v.contract, greq, v.guest_kind) do return true
	}
	core_viewer_fail(c, req, .Forbidden, CORE_GRANT_LOST)
	return false
}

// core_notify_session sends a notice about session s to every client whose
// grant covers it.
core_notify_session :: proc(c: ^Core, s: ^Core_Session, kind: u8, payload: []u8) {
	for &v in c.viewers do if v.used && core_viewer_may_read(&v, s, c.clock.mono_ns) do ipc.notify(&c.srv, v.peer, kind, payload)
}

// core_viewer_narrow answers MSG_NARROW: the client keeps only what it asks
// for, if that is within what it had, and acts as the principal it names
// (only while it still has the local grant: a transport's opener naming the
// connection it hands to an adapter). `remote` is one-way: Local → Remote.
core_viewer_narrow :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Narrow_Request
	if !ipc.request_decode(req, &m, proto.dec_narrow) do return
	v := core_viewer_of(c, req.peer)
	if v == nil do return
	cid := core_client_id(v.peer)
	kind_after := v.guest_kind
	if m.remote do kind_after = .Remote
	if v.guest_kind == .Remote && !m.remote {
		_narrow_deny(c, req, v, "a remote connection cannot become local")
		return
	}
	// Its confined sessions joined as Local and would stay so: they never turn Remote with it.
	c.state_dirty = true // core_confine_created_by sweeps
	if m.remote && v.guest_kind == .Local && core_confine_created_by(&c.confines, v.peer) {
		_narrow_deny(c, req, v, "a connection with live confined sessions cannot become remote")
		return
	}
	if m.remote && v.guest_kind != .Remote && core_remote_count(c) >= CORE_MAX_REMOTE {
		core_audit(c, {event = "deny", client = cid, principal = principal_text(&v.principal), kind = req.kind, reason = CORE_REMOTE_BUSY_REASON})
		core_viewer_fail(c, req, .Busy, CORE_REMOTE_BUSY_REASON)
		return
	}
	left := proto.contract_remaining(v.contract, time.Duration(c.clock.mono_ns - v.granted_at))
	if !proto.contract_within(m.contract, left, kind_after) {
		_narrow_deny(c, req, v, "a client may only narrow its grant")
		return
	}
	if len(m.principal) > 0 {
		if !v.local {
			_narrow_deny(c, req, v, "only a client with the local grant names a principal")
			return
		}
		if problem := _principal_problem(m.principal); problem != "" {
			core_viewer_fail(c, req, .Bad_Request, problem)
			return
		}
	}
	kept, fits := proto.contract_keep(&v.keep, m.contract)
	if !fits {
		core_viewer_fail(c, req, .Bad_Request, "the contract names more than a core keeps")
		return
	}
	target_princ := m.principal if len(m.principal) > 0 else principal_text(&v.principal)
	pu: ^Core_Principal_Uses
	if v.confine == 0 && target_princ != CORE_PRINCIPAL_LOCAL {
		pu = core_principal_uses_get(c, target_princ)
		if pu == nil {
			core_viewer_fail(c, req, .Busy, "too many active principals")
			return
		}
	}
	if len(m.principal) > 0 do v.principal = principal_of(m.principal)
	if pu != nil do v.principal_uses = pu
	v.contract, v.granted_at, v.local = kept, c.clock.mono_ns, false
	v.guest_kind = kind_after
	core_audit(c, {event = "narrow", client = cid, principal = principal_text(&v.principal), kind = req.kind, remote = m.remote})
	ipc.reply(&c.srv, req^)
	core_viewer_recheck_attaches(c, v.peer) // what it no longer covers closes now, not at its next frame
}

// core_remote_count: the connections that are Remote now (a NARROW with
// remote=true, or a process of a session a Remote connection confined).
core_remote_count :: proc(c: ^Core) -> (n: int) {
	for &v in c.viewers do if v.used && v.guest_kind == .Remote do n += 1
	return
}

@(private = "file")
_narrow_deny :: proc(c: ^Core, req: ^ipc.Request, v: ^Core_Viewer, reason: string) {
	core_audit(c, {event = "deny", client = core_client_id(v.peer), principal = principal_text(&v.principal), kind = req.kind, reason = reason})
	core_viewer_fail(c, req, .Forbidden, reason)
}

@(private = "file")
_resolve_target :: proc(c: ^Core, v: ^Core_Viewer, req: ^ipc.Request, scoped: bool) -> (id: u32, owned: bool, name: string) {
	if !scoped do return 0, false, ""
	r := ipc.request_peek(req)
	id = codec.wr_u32(&r)
	if s := core_session_find(c, id); s != nil {
		owned, name = core_viewer_owns(v, s), core_session_name(s)
	}
	return
}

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
	case proto.MSG_ATTACH, proto.MSG_OBSERVE, proto.MSG_READ, proto.MSG_WATCH, proto.MSG_SNAPSHOT, proto.MSG_SETTLE, proto.MSG_ELEMENTS, proto.MSG_BLOCK_SUB:
		return .Observe, true, true, true
	case proto.MSG_SEND, proto.MSG_SESSION_SIGNAL, proto.MSG_ACT, proto.MSG_LEASE, proto.MSG_LEASE_RELEASE, proto.MSG_LEASE_MODE:
		return .Act, true, true, true
	}
	return .Spawn, false, true, false
}
