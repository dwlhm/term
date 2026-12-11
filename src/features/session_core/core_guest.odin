package feature_session_core

// Guests of a process tree (G-L3, kompas "termctl guest"): a wrapper registers
// a process instance (pid and start time, so a reused pid is another
// instance) with a contract (MSG_GUEST_START). A connection whose process
// descends from a live instance joins with that contract, as that name. A
// guest inside a guest only narrows: its contract is the intersection of its
// parent's and the one it asks for. The honest limit: a process that leaves
// the tree (a daemon reparented to init) is no longer inside it, and a
// connection whose pid the transport could not tell (0) keeps the local grant.

import "core:time"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import pi "../../platform/procinfo"
import codec "../../../packages/ipc/codec"

CORE_MAX_GUESTS   :: 32
CORE_GUEST_DEPTH  :: 64 // ancestors looked at: a deeper tree is not followed

Core_Guest :: struct {
	used:       bool,
	id:         u32,
	proc_id:    pi.Proc_Id,
	name:       Principal,
	parent:     u32, // the guest that registered it; 0 = the local owner
	kind:       proto.Guest_Kind, // the registering connection's: its processes join as remote as it was
	by:         ipc.Peer, // the connection that registered it
	granted_at: i64,
	used_counts: [proto.Grant_Class]u32, // the uses of every connection joined through it
	contract:   proto.Contract, // lives in keep
	keep:       proto.Contract_Keep,
}

Core_Guests :: struct {
	items:   [CORE_MAX_GUESTS]Core_Guest,
	next_id: u32,
}

Guest_Add_Error :: enum { None, Full, Too_Big }

core_guest_alive :: proc(g: ^Core_Guest) -> bool {
	_, start_ns, ok := pi.proc_info(g.proc_id.pid)
	return ok && start_ns == g.proc_id.start_ns
}

// core_guest_sweep drops the guests whose process is gone or is another
// instance of its pid.
core_guest_sweep :: proc(gs: ^Core_Guests) {
	for &g in gs.items do if g.used && !core_guest_alive(&g) do g = {}
}

core_guest_count :: proc(gs: ^Core_Guests) -> (n: int) {
	for &g in gs.items do if g.used do n += 1
	return
}

// core_guest_registered_by: a live guest that connection peer registered.
core_guest_registered_by :: proc(gs: ^Core_Guests, peer: ipc.Peer) -> bool {
	core_guest_sweep(gs)
	for &g in gs.items do if g.used && g.by == peer do return true
	return false
}

core_guest_by_id :: proc(gs: ^Core_Guests, id: u32) -> ^Core_Guest {
	if id == 0 do return nil
	for &g in gs.items do if g.used && g.id == id do return &g
	return nil
}

// core_guest_find: the guest nearest to the process (ancestors[0]) that holds
// the same instance: pid and start time.
core_guest_find :: proc(gs: ^Core_Guests, ancestors: []pi.Proc_Id) -> ^Core_Guest {
	for a in ancestors {
		for &g in gs.items do if g.used && g.proc_id == a do return &g
	}
	return nil
}

// core_guest_add registers an instance with contract (kept in the entry).
core_guest_add :: proc(gs: ^Core_Guests, id: pi.Proc_Id, name: string, by: ^Core_Viewer, contract: proto.Contract, now: i64) -> (g: ^Core_Guest, err: Guest_Add_Error) {
	for &slot in gs.items do if !slot.used {
		kept, fits := proto.contract_keep(&slot.keep, contract)
		if !fits do return nil, .Too_Big
		gs.next_id += 1
		slot.used, slot.id, slot.proc_id, slot.name = true, gs.next_id, id, principal_of(name)
		slot.parent, slot.kind, slot.by = by.guest, by.guest_kind, by.peer
		slot.granted_at, slot.contract = now, kept
		return &slot, .None
	}
	return nil, .Full
}

Guest_Join :: enum { Local, Guest, Untraceable }

// core_guest_join gives v the contract of the guest its process belongs to.
// A process already gone cannot be placed in a tree (a child may hold its
// connection): while any guest is registered, v gets nothing (Untraceable).
core_guest_join :: proc(gs: ^Core_Guests, v: ^Core_Viewer) -> Guest_Join {
	if v.pid <= 0 do return .Local
	core_guest_sweep(gs)
	chain: [CORE_GUEST_DEPTH]pi.Proc_Id
	n := pi.proc_ancestors(v.pid, chain[:])
	if n == 0 {
		if core_guest_count(gs) == 0 do return .Local
		v.contract, v.local = CORE_CONTRACT_NONE, false
		return .Untraceable
	}
	g := core_guest_find(gs, chain[:n])
	if g == nil do return .Local
	kept, fits := proto.contract_keep(&v.keep, g.contract)
	v.contract = kept if fits else CORE_CONTRACT_NONE
	v.local, v.principal, v.granted_at, v.guest, v.guest_kind = false, g.name, g.granted_at, g.id, g.kind
	v.guest_ref = g
	return .Guest
}

// core_guest_effective: what a guest registered by v may hold: the contract
// asked for, cut by what v has left unless v is the local owner.
core_guest_effective :: proc(v: ^Core_Viewer, asked: proto.Contract, now: i64) -> proto.Contract {
	if v.local do return asked
	left := proto.contract_remaining(v.contract, time.Duration(now - v.granted_at))
	return proto.contract_intersect(left, asked, v.guest_kind, context.temp_allocator)
}

// core_viewer_guest_start answers MSG_GUEST_START.
core_viewer_guest_start :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Guest_Start_Request
	if !ipc.request_decode(req, &m, proto.dec_guest_start) do return
	v := core_viewer_of(c, req.peer)
	if v == nil do return
	if problem := _guest_problem(m); problem != "" {
		core_viewer_fail(c, req, .Bad_Request, problem)
		return
	}
	core_guest_sweep(&c.guests)
	c.state_dirty = true
	if !_in_tree(v.pid, i32(m.pid)) {
		reason := "a guest is the sender's own process or one it started"
		core_audit(c, {event = "deny", client = core_client_id(v.peer), principal = principal_text(&v.principal), kind = req.kind, pid = i32(m.pid), reason = reason})
		core_viewer_fail(c, req, .Forbidden, reason)
		return
	}
	if !v.local && !_may_name(v, m.name) {
		reason := "a guest inside a guest takes its parent's name or one its grant lists"
		core_audit(c, {event = "deny", client = core_client_id(v.peer), principal = principal_text(&v.principal), kind = req.kind, pid = i32(m.pid), reason = reason})
		core_viewer_fail(c, req, .Forbidden, reason)
		return
	}
	now := c.clock.mono_ns
	g, err := core_guest_add(&c.guests, {i32(m.pid), m.start_ns}, m.name, v, core_guest_effective(v, m.contract, now), now)
	switch err {
	case .Full: core_viewer_fail(c, req, .Busy, "no free guest slot")
	case .Too_Big: core_viewer_fail(c, req, .Bad_Request, "the contract names more than a core keeps")
	case .None:
		core_audit(c, {event = "guest", client = core_client_id(v.peer), principal = principal_text(&g.name), kind = req.kind, target = g.id, pid = g.proc_id.pid, auth = proto.auth_name(m.auth)})
		b: [4]u8
		w := codec.wire_writer(b[:])
		codec.ww_u32(&w, g.id)
		ipc.reply(&c.srv, req^, codec.wire_bytes_written(&w))
	}
}

// _guest_problem: the request names a live process instance and a usable name.
@(private = "file")
_guest_problem :: proc(m: proto.Guest_Start_Request) -> string {
	if m.name == "" do return "a guest has a name"
	if problem := _principal_problem(m.name); problem != "" do return problem
	if m.pid == 0 || m.pid > u32(max(i32)) do return "no live process with that pid and start time"
	_, start_ns, ok := pi.proc_info(i32(m.pid))
	if !ok || start_ns != m.start_ns do return "no live process with that pid and start time"
	return ""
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

// _in_tree: pid is the sender's process or one below it.
@(private = "file")
_in_tree :: proc(sender, pid: i32) -> bool {
	if sender <= 0 do return false
	chain: [CORE_GUEST_DEPTH]pi.Proc_Id
	for a in chain[:pi.proc_ancestors(pid, chain[:])] do if a.pid == sender do return true
	return false
}
