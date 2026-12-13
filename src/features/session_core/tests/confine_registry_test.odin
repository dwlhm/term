package feature_session_core_tests

// The confinement registry (core_confine.odin) without a core: a process is
// placed by its POSIX session; one already gone gets nothing while any
// confinement lives; what a confined client confines is within what it has.

import "core:c"
import "core:os"
import "core:sys/posix"
import "core:testing"
import "core:time"
import core ".."
import proto "../../../../packages/session_wire"
import pi "../../../platform/procinfo"

@(private = "file")
_viewer_at :: proc(pid: i32) -> ^core.Core_Viewer {
	v := new(core.Core_Viewer)
	v^ = {used = true, contract = core.CORE_CONTRACT_LOCAL, local = true, principal = core.principal_of(core.CORE_PRINCIPAL_LOCAL), pid = pid}
	return v
}

// The local owner creates them: Local, no parent confinement.
@(private = "file")
_owner := core.Core_Viewer{guest_kind = .Local, local = true}

// A process of a confinement's POSIX session joins it, one of another stays
// the owner's, an unknown pid is the owner's; the registry holds
// CORE_MAX_CONFINES.
@(test)
test_a_process_joins_the_confinement_of_its_posix_session :: proc(t: ^testing.T) {
	cs := new(core.Core_Confines)
	defer free(cs)
	self := i32(posix.getpid())
	sid, ok := pi.proc_sid(self)
	if !testing.expect(t, ok, "the test's own POSIX session") do return
	scratch: proto.Contract_Scratch
	narrow := proto.narrow_contract(false, false, true, nil, 0, false, &scratch)
	g, err := core.core_confine_add(cs, 1, "me", &_owner, narrow, 0)
	testing.expect_value(t, err, core.Confine_Add_Error.None)
	unknown := _viewer_at(0)
	defer free(unknown)
	testing.expect_value(t, core.core_confine_join(cs, unknown), core.Confine_Join.Local)
	before := _viewer_at(self)
	defer free(before)
	testing.expect_value(t, core.core_confine_join(cs, before), core.Confine_Join.Local)
	g.sid = sid
	known := _viewer_at(self)
	defer free(known)
	testing.expect_value(t, core.core_confine_join(cs, known), core.Confine_Join.Confined)
	testing.expect(t, !known.local && known.confine == g.id && core.principal_text(&known.principal) == "me", "with its name")
	for i in 1 ..< core.CORE_MAX_CONFINES do core.core_confine_add(cs, u32(i) + 1, "x", &_owner, narrow, 0)
	_, err = core.core_confine_add(cs, 99, "one more", &_owner, narrow, 0)
	testing.expect_value(t, err, core.Confine_Add_Error.Full)
}

@(private = "file")
_parents :: proc(s: ^[4]proto.Contract_Scratch) -> (cs: [4]proto.Contract) {
	cs[0] = proto.narrow_contract(false, false, true, nil, 0, false, &s[0])
	cs[1] = proto.narrow_contract(true, false, true, nil, 0, false, &s[1])
	cs[2] = proto.narrow_contract(true, true, false, {1, 2}, 10 * time.Second, false, &s[2])
	cs[3] = proto.narrow_contract(true, false, false, {2}, 5 * time.Second, true, &s[3])
	return
}

// Whatever a confined client asks for a session it creates, what the session
// gets is within what the client has.
@(test)
test_a_session_a_confined_client_confines_is_within_its_grant :: proc(t: ^testing.T) {
	ps, cs: [4]proto.Contract_Scratch
	parents, asked := _parents(&ps), _parents(&cs)
	for parent in parents do for want in asked {
		v := _viewer_at(1)
		v.local, v.contract, v.granted_at = false, parent, 0
		got := core.core_confine_effective(v, want, 1_000_000)
		testing.expect(t, proto.contract_within(got, parent, .Local), "the effective contract is within the parent's")
		free(v)
	}
	owner := _viewer_at(1)
	defer free(owner)
	got := core.core_confine_effective(owner, asked[1], 0)
	testing.expect(t, proto.contract_within(got, asked[1], .Local) && proto.contract_within(asked[1], got, .Local), "the local owner gets what it asks for")
}

// A connection whose process is gone by the time the core meets it cannot
// be placed (it may live on in a child that inherited it): while a
// confinement lives it gets nothing; with none it stays the local owner.
@(test)
test_a_process_that_is_gone_joins_closed_while_a_confinement_lives :: proc(t: ^testing.T) {
	p, err := os.process_start({command = {"/usr/bin/true"}})
	if !testing.expect(t, err == nil, "a process to outlive") do return
	_, _ = os.process_wait(p)
	gone := i32(p.pid)
	cs := new(core.Core_Confines)
	defer free(cs)
	alone := _viewer_at(gone)
	defer free(alone)
	core.core_confine_join(cs, alone)
	testing.expect(t, alone.local, "no confinement: the local owner, as before")

	scratch: proto.Contract_Scratch
	_, add_err := core.core_confine_add(cs, 1, "me", &_owner, proto.narrow_contract(false, false, true, nil, 0, false, &scratch), 0)
	testing.expect_value(t, add_err, core.Confine_Add_Error.None) // awaiting its spawn: alive
	v := _viewer_at(gone)
	defer free(v)
	testing.expect_value(t, core.core_confine_join(cs, v), core.Confine_Join.Untraceable)
	testing.expect(t, !v.local, "a confinement lives: not the local owner")
	testing.expect(t, !proto.contract_allows(v.contract, {cls = .Observe, target_other = true, session_id = 1}, .Local), "and allowed nothing")
}

// A process a holder spawned for a confined session can connect before the
// holder's SPAWNED names its pid: it gets nothing (Pending) until the pid is
// known, then that session's grant; a process of another POSIX session stays
// the owner's.
@(test)
test_a_confined_sessions_process_before_its_spawned_is_pending :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	ready, hold: [2]posix.FD
	if !testing.expect(t, posix.pipe(&ready) == .OK && posix.pipe(&hold) == .OK, "pipes") do return
	leader := posix.fork() // as a holder's child: it leads a POSIX session of its own
	if !testing.expect(t, leader >= 0, "fork") do return
	if leader == 0 {
		posix.close(ready[0]); posix.close(hold[1])
		posix.setsid()
		b := [1]u8{'r'}
		posix.write(ready[1], raw_data(b[:]), 1)
		posix.read(hold[0], raw_data(b[:]), 1)
		posix._exit(0)
	}
	posix.close(ready[1]); posix.close(hold[0])
	defer {
		posix.close(hold[1])
		status: c.int
		for posix.waitpid(leader, &status, {}) == -1 && posix.errno() == .EINTR {}
		posix.close(ready[0])
	}
	b: [1]u8
	posix.read(ready[0], raw_data(b[:]), 1)
	cs := new(core.Core_Confines)
	defer free(cs)
	scratch: proto.Contract_Scratch
	g, err := core.core_confine_add(cs, 3, "agent", &_owner, proto.narrow_contract(false, false, true, nil, 0, false, &scratch), 0)
	if !testing.expect_value(t, err, core.Confine_Add_Error.None) do return
	g.holder_pid = i32(posix.getpid())

	early := _viewer_at(i32(leader))
	defer free(early)
	testing.expect_value(t, core.core_confine_join(cs, early), core.Confine_Join.Pending)
	testing.expect(t, !early.local && early.pending_sid == i32(leader) && early.contract.observe.omitted, "nothing until the spawn is known")
	self := _viewer_at(i32(posix.getpid()))
	defer free(self)
	testing.expect_value(t, core.core_confine_join(cs, self), core.Confine_Join.Local)

	g.sid = i32(leader) // SPAWNED
	late := _viewer_at(i32(leader))
	defer free(late)
	testing.expect_value(t, core.core_confine_join(cs, late), core.Confine_Join.Confined)
	testing.expect(t, !late.local && core.principal_text(&late.principal) == "agent" && !late.contract.observe.omitted && late.contract.act.omitted, "then the session's grant")
}

// A confined session killed before its holder's SPAWNED keeps its
// confinement awaiting the spawn: the program may run on. SPAWNED then names
// its POSIX session, which keeps it while it has processes. A spawn awaited
// from a holder that is gone never comes.
@(test)
test_a_confinement_killed_before_its_spawn_awaits_it :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	ready, hold: [2]posix.FD
	if !testing.expect(t, posix.pipe(&ready) == .OK && posix.pipe(&hold) == .OK, "pipes") do return
	leader := posix.fork()
	if !testing.expect(t, leader >= 0, "fork") do return
	if leader == 0 {
		posix.close(ready[0]); posix.close(hold[1])
		posix.setsid()
		b := [1]u8{'r'}
		posix.write(ready[1], raw_data(b[:]), 1)
		posix.read(hold[0], raw_data(b[:]), 1)
		posix._exit(0)
	}
	posix.close(ready[1]); posix.close(hold[0])
	b: [1]u8
	posix.read(ready[0], raw_data(b[:]), 1)
	cr := core.core_new()
	defer core.core_destroy(cr)
	scratch: proto.Contract_Scratch
	narrow := proto.narrow_contract(false, false, true, nil, 0, false, &scratch)
	g, err := core.core_confine_add(&cr.confines, 9, "agent", &_owner, narrow, 0)
	if !testing.expect_value(t, err, core.Confine_Add_Error.None) do return
	g.holder_pid = i32(posix.getpid()) // session 9: no longer in the core
	testing.expect(t, core.core_confine_alive(g), "awaiting the spawn of a killed session")
	core.core_confine_spawned(cr, 9, i32(leader))
	testing.expect(t, g.sid == i32(leader) && !g.session_live && core.core_confine_alive(g), "then kept by its POSIX session")
	posix.close(hold[1])
	status: c.int
	for posix.waitpid(leader, &status, {}) == -1 && posix.errno() == .EINTR {}
	posix.close(ready[0])
	testing.expect(t, !core.core_confine_alive(g), "until nothing of it lives")

	h, _ := core.core_confine_add(&cr.confines, 10, "agent", &_owner, narrow, 0)
	h.holder_pid = i32(leader) // reaped: no such holder
	testing.expect(t, !core.core_confine_alive(h), "a holder that is gone spawns nothing")
	core.core_confine_spawned(cr, 11, 0)
	f, _ := core.core_confine_add(&cr.confines, 12, "agent", &_owner, narrow, 0)
	f.holder_pid = i32(posix.getpid())
	core.core_confine_spawned(cr, 12, 0)
	testing.expect(t, !core.core_confine_alive(f), "a failed spawn leaves nothing to confine")
}

// Uses count up the chain (formal/session/Quota.tla Q1): A (spawn max 2)
// confined B, B confined C, each inheriting max 2; the tree spends A's two,
// whichever confinement spends them. A use limit "once" is the chain's too.
@(test)
test_uses_count_at_every_confinement_up_the_chain :: proc(t: ^testing.T) {
	cs := new(core.Core_Confines)
	defer free(cs)
	once := proto.Expiry_Field{use_limit = .Once}
	k := proto.Contract{
		spawn   = {rule = {max = {present = true, limit = 2}, expiry = {use_limit = .Unlimited}}},
		observe = {rule = {sessions = {any = true}, expiry = once}},
		act = {omitted = true}, kill = {omitted = true}, shape = {omitted = true},
	}
	a, _ := core.core_confine_add(cs, 1, "agent", &_owner, k, 0)
	by_a := core.Core_Viewer{guest_kind = .Local, confine = a.id}
	b, _ := core.core_confine_add(cs, 2, "agent", &by_a, k, 0)
	by_b := core.Core_Viewer{guest_kind = .Local, confine = b.id}
	c, _ := core.core_confine_add(cs, 3, "agent", &by_b, k, 0)
	testing.expect(t, b.parent == a.id && c.parent == b.id, "a chain A > B > C")

	testing.expect(t, core.core_confine_chain_allows(cs, c, .Spawn), "room at B and A")
	core.core_confine_chain_spend(cs, c, .Spawn)
	testing.expect(t, b.used_counts[.Spawn] == 1 && a.used_counts[.Spawn] == 1 && c.used_counts[.Spawn] == 0, "C's use counts at B and A (its own count is the viewer's)")
	a.used_counts[.Spawn] += 1 // A spends its second itself
	testing.expect(t, !core.core_confine_chain_allows(cs, c, .Spawn), "A's max is spent: nothing below it spawns")
	testing.expect(t, !core.core_confine_chain_allows(cs, b, .Spawn), "nor B")
	testing.expect(t, core.core_confine_chain_allows(cs, a, .Spawn), "A's own room is its contract's to judge, not the chain's")

	testing.expect(t, core.core_confine_chain_allows(cs, c, .Observe), "observe once: unused")
	core.core_confine_chain_spend(cs, c, .Observe)
	testing.expect(t, !core.core_confine_chain_allows(cs, b, .Observe), "once for the chain, not per confinement")
}

// A confinement nothing of which lives stays while one below it does: it
// keeps counting their uses (formal/session/Quota.tla, hier_sweep).
@(test)
test_a_confinement_stays_while_one_below_it_lives :: proc(t: ^testing.T) {
	cs := new(core.Core_Confines)
	defer free(cs)
	scratch: proto.Contract_Scratch
	narrow := proto.narrow_contract(false, false, true, nil, 0, false, &scratch)
	a, _ := core.core_confine_add(cs, 1, "agent", &_owner, narrow, 0)
	a.sid, a.session_live = 999_999, false // its session ended, its POSIX session has no process
	by_a := core.Core_Viewer{guest_kind = .Local, confine = a.id}
	b, _ := core.core_confine_add(cs, 2, "agent", &by_a, narrow, 0) // awaiting its spawn: alive
	b.holder_pid = i32(posix.getpid())
	core.core_confine_sweep(cs)
	testing.expect(t, core.core_confine_by_id(cs, a.id) != nil, "A stays while B lives")
	b.session_live = false
	core.core_confine_sweep(cs)
	testing.expect_value(t, core.core_confine_count(cs), 0)
}
