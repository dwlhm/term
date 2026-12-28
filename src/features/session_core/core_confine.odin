package feature_session_core

// Confined sessions (CREATE's confinement, PROTOCOL.md "Confined sessions";
// formal/session/Confine.tla C1, sess_sid): every process of the POSIX
// session a confined session's program leads joins with its contract, as its
// name. A process is placed by getsid, not by its ancestors, so init adopting
// it (its parent ended) changes nothing, and a confinement lasts while its
// session runs or any process of that POSIX session lives. A session a client
// without the local grant starts is confined to what that client has left,
// so confinements only narrow. The honest limit: a process that calls setsid
// itself leaves its POSIX session, and a connection whose pid the transport
// could not tell (0) keeps the local grant.

import "core:time"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import pi "../../platform/procinfo"

CORE_MAX_CONFINES :: 32

Core_Confine :: struct {
	used:         bool,
	id:           u32,
	session:      u32, // the confined session's id
	sid:          i32, // its POSIX session (its program's pid); 0 = not spawned yet
	holder_pid:   i32, // the holder that spawns it: its child leads the POSIX session
	session_live: bool, // the session runs, or (sid 0) its holder may still spawn it
	name:         Principal,
	parent:       u32, // the confinement of the client that created it; 0 = the local owner
	kind:         proto.Guest_Kind, // the creating client's: its processes join as remote as it was
	by:           ipc.Peer, // the client that created it
	granted_at:   i64,
	used_counts:  [proto.Grant_Class]u32, // the uses of every client joined through it
	contract:     proto.Contract, // lives in keep
	keep:         proto.Contract_Keep,
}

Core_Confines :: struct {
	items:   [CORE_MAX_CONFINES]Core_Confine,
	next_id: u32,
}

Confine_Add_Error :: enum { None, Full, Too_Big }

core_confine_alive :: proc(g: ^Core_Confine) -> bool {
	if g.sid == 0 do return g.session_live && (g.holder_pid <= 0 || _holder_alive(g.holder_pid))
	return g.session_live || pi.sid_has_members(g.sid)
}

// _holder_alive: a spawn awaited from a holder that is gone never comes.
@(private = "file")
_holder_alive :: proc(pid: i32) -> bool {
	_, _, ok := pi.proc_info(pid)
	return ok
}

// core_confine_sweep drops the confinements nothing of which lives any
// more, and none below which does: a confinement keeps counting the uses of
// the sessions started under it (core_confine_chain_allows), so it goes only
// with the last of them (formal/session/Quota.tla, hier_sweep).
core_confine_sweep :: proc(cs: ^Core_Confines) {
	keep: [CORE_MAX_CONFINES]bool
	for &g, i in cs.items do keep[i] = g.used && core_confine_alive(&g)
	for changed := true; changed; {
		changed = false
		for &g, i in cs.items do if keep[i] && g.parent != 0 {
			for &p, j in cs.items do if !keep[j] && p.used && p.id == g.parent {
				keep[j], changed = true, true
			}
		}
	}
	for &g, i in cs.items do if g.used && !keep[i] do g = {}
}

// core_confine_chain_allows: every confinement above g still has room for
// one more use of cls (its max and use limit, counted with the uses of all
// below it). What g itself allows its contract decides; the chain only
// counts, as cgroup v2's pids controller counts a cgroup with its
// descendants (formal/session/Quota.tla, Q1).
core_confine_chain_allows :: proc(cs: ^Core_Confines, g: ^Core_Confine, cls: proto.Grant_Class) -> bool {
	for a := core_confine_by_id(cs, g.parent); a != nil; a = core_confine_by_id(cs, a.parent) {
		used := a.used_counts[cls]
		use := proto.Use_Req.First if used == 0 else .Subsequent
		switch cls {
		case .Spawn:
			e := a.contract.spawn
			if e.omitted || !proto.max_allows(e.rule.max, used) || !proto.use_allows(e.rule.expiry.use_limit, use) do return false
		case .Observe, .Act, .Kill, .Shape:
			e := _sess_entry(&a.contract, cls)
			if e.omitted || !proto.use_allows(e.rule.expiry.use_limit, use) do return false
		}
	}
	return true
}

// core_confine_chain_spend counts one use of cls at every confinement above g.
core_confine_chain_spend :: proc(cs: ^Core_Confines, g: ^Core_Confine, cls: proto.Grant_Class) {
	for a := core_confine_by_id(cs, g.parent); a != nil; a = core_confine_by_id(cs, a.parent) do a.used_counts[cls] += 1
}

@(private = "file")
_sess_entry :: proc(c: ^proto.Contract, cls: proto.Grant_Class) -> proto.Entry(proto.Sess_Rule) {
	#partial switch cls {
	case .Observe: return c.observe
	case .Act:     return c.act
	case .Kill:    return c.kill
	}
	return c.shape
}

core_confine_count :: proc(cs: ^Core_Confines) -> (n: int) {
	for &g in cs.items do if g.used do n += 1
	return
}

// core_confine_created_by: a live confinement client peer created.
core_confine_created_by :: proc(cs: ^Core_Confines, peer: ipc.Peer) -> bool {
	core_confine_sweep(cs)
	for &g in cs.items do if g.used && g.by == peer do return true
	return false
}

core_confine_by_id :: proc(cs: ^Core_Confines, id: u32) -> ^Core_Confine {
	if id == 0 do return nil
	for &g in cs.items do if g.used && g.id == id do return &g
	return nil
}

// core_confine_of_sid: the confinement of POSIX session sid.
core_confine_of_sid :: proc(cs: ^Core_Confines, sid: i32) -> ^Core_Confine {
	if sid <= 0 do return nil
	for &g in cs.items do if g.used && g.sid == sid do return &g
	return nil
}

// core_confine_of_session: the confinement of session id.
core_confine_of_session :: proc(cs: ^Core_Confines, id: u32) -> ^Core_Confine {
	if id == 0 do return nil
	for &g in cs.items do if g.used && g.session == id do return &g
	return nil
}

// core_confine_spawned: the holder spawned session id's program as pid,
// whether the core still has the session or not (killed before SPAWNED, its
// program may outlive it); 0 = it failed, so no process of it exists.
core_confine_spawned :: proc(c: ^Core, id: u32, pid: i32) {
	g := core_confine_of_session(&c.confines, id)
	if g == nil || g.sid != 0 do return
	if pid > 0 do g.sid = pid // its program leads the POSIX session (login_tty / setsid)
	else do g.session_live = false
	if core_session_find(c, id) == nil do g.session_live = false
	c.state_dirty = true
	core_viewers_place_pending(c)
}

// _spawn_pending: sid's leader is the child of a holder spawning a confined
// session whose SPAWNED has not come yet, so its pid is not known: the
// process may be that session's (a program can connect before its holder
// reports the spawn).
@(private = "file")
_spawn_pending :: proc(cs: ^Core_Confines, sid: i32) -> bool {
	ppid, _, ok := pi.proc_info(sid)
	if !ok do return false
	for &g in cs.items do if g.used && g.sid == 0 && g.session_live && g.holder_pid > 0 && g.holder_pid == ppid do return true
	return false
}

// core_confine_add registers a confinement of session as name with
// contract (kept in the entry), created by by; its POSIX session is told by
// SPAWNED.
core_confine_add :: proc(cs: ^Core_Confines, session: u32, name: string, by: ^Core_Viewer, contract: proto.Contract, now: i64) -> (g: ^Core_Confine, err: Confine_Add_Error) {
	for &slot in cs.items do if !slot.used {
		kept, fits := proto.contract_keep(&slot.keep, contract)
		if !fits do return nil, .Too_Big
		cs.next_id += 1
		slot.used, slot.id, slot.session, slot.session_live, slot.name = true, cs.next_id, session, true, principal_of(name)
		slot.parent, slot.kind, slot.by = by.confine, by.guest_kind, by.peer
		slot.granted_at, slot.contract = now, kept
		// A session spawned by a narrowed named principal starts with the uses
		// that principal already spent (so spawning cannot reset max/once).
		if by.confine == 0 && by.principal_uses != nil && by.principal_uses.used {
			slot.used_counts = by.principal_uses.used_counts
		}
		return &slot, .None
	}
	return nil, .Full
}

Confine_Join :: enum { Local, Confined, Untraceable, Pending }

// core_confine_join gives v the contract of the confinement its POSIX
// session is. A process already gone cannot be placed (a child may hold its
// connection): while any confinement lives, v gets nothing (Untraceable). A
// process that may belong to a confined session not spawned yet gets nothing
// until SPAWNED places it again (Pending, v.pending_sid).
core_confine_join :: proc(cs: ^Core_Confines, v: ^Core_Viewer) -> Confine_Join {
	if v.pid <= 0 do return .Local
	core_confine_sweep(cs)
	sid, ok := pi.proc_sid(v.pid)
	if !ok {
		if core_confine_count(cs) == 0 do return .Local
		v.contract, v.local = CORE_CONTRACT_NONE, false
		return .Untraceable
	}
	if g := core_confine_of_sid(cs, sid); g != nil {
		kept, fits := proto.contract_keep(&v.keep, g.contract)
		v.contract = kept if fits else CORE_CONTRACT_NONE
		v.local, v.principal, v.granted_at, v.confine, v.guest_kind = false, g.name, g.granted_at, g.id, g.kind
		v.confine_ref = g
		return .Confined
	}
	if _spawn_pending(cs, sid) {
		v.contract, v.local, v.pending_sid = CORE_CONTRACT_NONE, false, sid
		return .Pending
	}
	return .Local
}

// core_confine_effective: what a session v confines may hold: the contract
// asked for, cut by what v has left unless v is the local owner.
core_confine_effective :: proc(v: ^Core_Viewer, asked: proto.Contract, now: i64) -> proto.Contract {
	if v.local do return asked
	left := proto.contract_remaining(v.contract, time.Duration(now - v.granted_at))
	return proto.contract_intersect(left, asked, v.guest_kind, context.temp_allocator)
}

// Confine_Ask: what a CREATE's confinement comes to before the session
// exists; code is Fail_Code{} when it may go ahead.
Confine_Ask :: struct {
	confine:  bool,
	name:     string,
	contract: proto.Contract,
	code:     proto.Fail_Code,
	reason:   string,
}

// core_confine_ask: a session v creates is confined when v asks, or when v
// has no local grant (its sessions keep within it, asked or not: otherwise a
// session it starts would run as the local owner). The name is the one
// asked, else v's; a sender without the local grant hands out only its own
// name or one its grant lists in guests.
core_confine_ask :: proc(c: ^Core, v: ^Core_Viewer, m: proto.Create_Request, kind: u8) -> (a: Confine_Ask) {
	a.confine = m.confine || (v != nil && !v.local)
	if !a.confine do return
	if v == nil do return {code = .Forbidden, reason = "no such client"}
	a.name = m.principal if m.confine && len(m.principal) > 0 else ("" if v.local else principal_text(&v.principal))
	a.contract = m.contract if m.confine else v.contract
	switch {
	case a.name == "":
		a.code, a.reason = .Bad_Request, "a confined session has a name"
	case _principal_problem(a.name) != "":
		a.code, a.reason = .Bad_Request, _principal_problem(a.name)
	case !v.local && !_may_name(v, a.name):
		a.code, a.reason = .Forbidden, "a confined session takes its creator's name or one its grant lists"
		core_audit(c, {event = "deny", client = core_client_id(v.peer), principal = principal_text(&v.principal), kind = kind, reason = a.reason})
	}
	return
}

// core_confine registers s's confinement (a.code == {}); a FAIL code when
// no slot is free or the contract is too big to keep, s left as it is.
core_confine :: proc(c: ^Core, v: ^Core_Viewer, s: ^Core_Session, a: Confine_Ask) -> (code: proto.Fail_Code, reason: string) {
	now := c.clock.mono_ns
	core_confine_sweep(&c.confines)
	g, err := core_confine_add(&c.confines, s.id, a.name, v, core_confine_effective(v, a.contract, now), now)
	switch err {
	case .Full:    return .Busy, "no free confinement slot"
	case .Too_Big: return .Bad_Request, "the contract names more than a core keeps"
	case .None:
	}
	g.holder_pid = ipc.link_peer_pid(&c.holders[s.holder].link)
	s.owner, c.state_dirty = g.name, true
	core_audit(c, {event = "confine", client = core_client_id(v.peer), principal = principal_text(&g.name), kind = proto.MSG_CREATE, session = s.id, target = g.id})
	return {}, ""
}

// _may_name: a sender without the local grant hands out its own name or one
// its grant lists in guests; any other is another principal's (whose
// sessions an own-scope grant would then reach).
@(private = "file")
_may_name :: proc(v: ^Core_Viewer, name: string) -> bool {
	if name == principal_text(&v.principal) do return true
	for g in v.contract.guests do if g == name do return true
	return false
}
