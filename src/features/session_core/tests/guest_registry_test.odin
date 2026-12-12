package feature_session_core_tests

// The guest registry (core_guest.odin) without a core: an entry is an
// instance (pid and start time); only a live instance owns a tree; what a
// guest registers is within what it has.

import "core:c"
import "core:os"
import "core:sys/posix"
import "core:testing"
import "core:time"
import core ".."
import proto "../../../../packages/session_wire"
import pi "../../../platform/procinfo"

@(private = "file")
_sleeper :: proc(t: ^testing.T) -> (p: os.Process, id: pi.Proc_Id, ok: bool) {
	err: os.Error
	p, err = os.process_start({command = {"/bin/sleep", "30"}})
	if !testing.expect(t, err == nil, "a child to register") do return
	_, start_ns, got := pi.proc_info(i32(p.pid))
	return p, {i32(p.pid), start_ns}, got
}

@(private = "file")
_reap :: proc(p: os.Process) {
	_ = os.process_kill(p)
	_, _ = os.process_wait(p)
}

@(private = "file")
_viewer_at :: proc(pid: i32) -> ^core.Core_Viewer {
	v := new(core.Core_Viewer)
	v^ = {used = true, contract = core.CORE_CONTRACT_LOCAL, local = true, principal = core.principal_of(core.CORE_PRINCIPAL_LOCAL), pid = pid}
	return v
}


// The local owner registers them: Local, no parent guest.
@(private = "file")
_owner := core.Core_Viewer{guest_kind = .Local, local = true}

@(test)
test_guest_join_follows_the_process_instance_not_the_pid :: proc(t: ^testing.T) {
	child, id, ok := _sleeper(t)
	if !ok do return
	defer _reap(child)
	gs := new(core.Core_Guests)
	defer free(gs)
	scratch: proto.Contract_Scratch
	narrow := proto.narrow_contract(false, false, true, nil, 0, false, &scratch)
	stale := pi.Proc_Id{id.pid, id.start_ns + 1} // the pid, reused by another process
	_, err := core.core_guest_add(gs, stale, "old", &_owner, narrow, 0)
	testing.expect_value(t, err, core.Guest_Add_Error.None)
	testing.expect(t, core.core_guest_find(gs, {id}) == nil, "the same pid at another start time is no match")
	v := _viewer_at(id.pid)
	defer free(v)
	core.core_guest_join(gs, v)
	testing.expect(t, v.local && v.guest == 0, "a reused pid inherits nothing")
	testing.expect_value(t, core.core_guest_count(gs), 0)

	g, _ := core.core_guest_add(gs, id, "live", &_owner, narrow, 0)
	testing.expect(t, core.core_guest_find(gs, {{pid = 1, start_ns = 1}, id}) == g, "an ancestor instance matches")
	core.core_guest_join(gs, v)
	testing.expect(t, !v.local && v.guest == g.id, "the live instance's process joins as its guest")
	testing.expect(t, core.principal_text(&v.principal) == "live", "as the guest's name")
	testing.expect(t, !proto.contract_allows(v.contract, {cls = .Act}, .Local), "with its contract")
}

@(test)
test_guest_ends_with_its_process_and_an_unknown_pid_stays_local :: proc(t: ^testing.T) {
	child, id, ok := _sleeper(t)
	if !ok do return
	gs := new(core.Core_Guests)
	defer free(gs)
	scratch: proto.Contract_Scratch
	_, err := core.core_guest_add(gs, id, "gone", &_owner, proto.narrow_contract(false, false, true, nil, 0, false, &scratch), 0)
	testing.expect_value(t, err, core.Guest_Add_Error.None)
	core.core_guest_sweep(gs)
	testing.expect_value(t, core.core_guest_count(gs), 1)
	_reap(child)
	core.core_guest_sweep(gs)
	testing.expect_value(t, core.core_guest_count(gs), 0)

}

@(test)
test_guest_unknown_pid_keeps_the_local_grant_and_a_full_registry_is_busy :: proc(t: ^testing.T) {
	gs := new(core.Core_Guests)
	defer free(gs)
	self := i32(posix.getpid())
	_, start_ns, _ := pi.proc_info(self)
	scratch: proto.Contract_Scratch
	narrow := proto.narrow_contract(false, false, true, nil, 0, false, &scratch)
	_, err := core.core_guest_add(gs, {self, start_ns}, "me", &_owner, narrow, 0)
	testing.expect_value(t, err, core.Guest_Add_Error.None)
	unknown := _viewer_at(0)
	defer free(unknown)
	core.core_guest_join(gs, unknown)
	testing.expect(t, unknown.local && unknown.guest == 0, "pid 0 (unknown) is the local owner")
	known := _viewer_at(self)
	defer free(known)
	core.core_guest_join(gs, known)
	testing.expect(t, !known.local && known.guest != 0, "the same process with a known pid is its guest")
	for i in 1 ..< core.CORE_MAX_GUESTS do core.core_guest_add(gs, {i32(i) + 1_000_000, 1}, "x", &_owner, narrow, 0)
	_, err = core.core_guest_add(gs, {1_000_000, 1}, "one more", &_owner, narrow, 0)
	testing.expect_value(t, err, core.Guest_Add_Error.Full)
}

@(private = "file")
_parents :: proc(s: ^[4]proto.Contract_Scratch) -> (cs: [4]proto.Contract) {
	cs[0] = proto.narrow_contract(false, false, true, nil, 0, false, &s[0])
	cs[1] = proto.narrow_contract(true, false, true, nil, 0, false, &s[1])
	cs[2] = proto.narrow_contract(true, true, false, {1, 2}, 10 * time.Second, false, &s[2])
	cs[3] = proto.narrow_contract(true, false, false, {2}, 5 * time.Second, true, &s[3])
	return
}

// G-L3: whatever a guest asks for, what it gets is within its parent.
@(test)
test_guest_registered_by_a_guest_is_within_its_parent :: proc(t: ^testing.T) {
	ps, cs: [4]proto.Contract_Scratch
	parents, asked := _parents(&ps), _parents(&cs)
	for parent in parents do for want in asked {
		v := _viewer_at(1)
		v.local, v.contract, v.granted_at = false, parent, 0
		got := core.core_guest_effective(v, want, 1_000_000)
		testing.expect(t, proto.contract_within(got, parent, .Local), "the effective contract is within the parent's")
		free(v)
	}
	owner := _viewer_at(1)
	defer free(owner)
	got := core.core_guest_effective(owner, asked[1], 0)
	testing.expect(t, proto.contract_within(got, asked[1], .Local) && proto.contract_within(asked[1], got, .Local), "the local owner gets what it asks for")
}

// A connection whose process is gone by the time the core meets it cannot
// be placed in a tree (it may live on in a child that inherited it): while
// a guest is registered it gets nothing; with none it stays the local owner.
@(test)
test_guest_join_fails_closed_for_a_process_that_is_gone :: proc(t: ^testing.T) {
	p, err := os.process_start({command = {"/usr/bin/true"}})
	if !testing.expect(t, err == nil, "a process to outlive") do return
	_, _ = os.process_wait(p)
	gone := i32(p.pid)
	gs := new(core.Core_Guests)
	defer free(gs)
	alone := _viewer_at(gone)
	defer free(alone)
	core.core_guest_join(gs, alone)
	testing.expect(t, alone.local, "no guest registered: the local owner, as before")

	self := i32(posix.getpid())
	_, start_ns, _ := pi.proc_info(self)
	scratch: proto.Contract_Scratch
	_, add_err := core.core_guest_add(gs, {self, start_ns}, "me", &_owner, proto.narrow_contract(false, false, true, nil, 0, false, &scratch), 0)
	testing.expect_value(t, add_err, core.Guest_Add_Error.None)
	v := _viewer_at(gone)
	defer free(v)
	core.core_guest_join(gs, v)
	testing.expect(t, !v.local, "a guest is registered: not the local owner")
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
	gs := new(core.Core_Guests)
	defer free(gs)
	scratch: proto.Contract_Scratch
	g, err := core.core_guest_add(gs, {}, "agent", &_owner, proto.narrow_contract(false, false, true, nil, 0, false, &scratch), 0)
	if !testing.expect_value(t, err, core.Guest_Add_Error.None) do return
	g.session, g.session_live, g.holder_pid = 3, true, i32(posix.getpid())

	early := _viewer_at(i32(leader))
	defer free(early)
	testing.expect_value(t, core.core_guest_join(gs, early), core.Guest_Join.Pending)
	testing.expect(t, !early.local && early.pending_sid == i32(leader) && early.contract.observe.omitted, "nothing until the spawn is known")
	self := _viewer_at(i32(posix.getpid()))
	defer free(self)
	testing.expect_value(t, core.core_guest_join(gs, self), core.Guest_Join.Local)

	g.sid = i32(leader) // SPAWNED
	late := _viewer_at(i32(leader))
	defer free(late)
	testing.expect_value(t, core.core_guest_join(gs, late), core.Guest_Join.Guest)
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
	g, err := core.core_guest_add(&cr.guests, {}, "agent", &_owner, narrow, 0)
	if !testing.expect_value(t, err, core.Guest_Add_Error.None) do return
	g.session, g.session_live, g.holder_pid = 9, true, i32(posix.getpid()) // session 9: no longer in the core
	testing.expect(t, core.core_guest_alive(g), "awaiting the spawn of a killed session")
	core.core_guest_spawned(cr, 9, i32(leader))
	testing.expect(t, g.sid == i32(leader) && !g.session_live && core.core_guest_alive(g), "then kept by its POSIX session")
	posix.close(hold[1])
	status: c.int
	for posix.waitpid(leader, &status, {}) == -1 && posix.errno() == .EINTR {}
	posix.close(ready[0])
	testing.expect(t, !core.core_guest_alive(g), "until nothing of it lives")

	h, _ := core.core_guest_add(&cr.guests, {}, "agent", &_owner, narrow, 0)
	h.session, h.session_live, h.holder_pid = 10, true, i32(leader) // reaped: no such holder
	testing.expect(t, !core.core_guest_alive(h), "a holder that is gone spawns nothing")
	core.core_guest_spawned(cr, 11, 0)
	f, _ := core.core_guest_add(&cr.guests, {}, "agent", &_owner, narrow, 0)
	f.session, f.session_live, f.holder_pid = 12, true, i32(posix.getpid())
	core.core_guest_spawned(cr, 12, 0)
	testing.expect(t, !core.core_guest_alive(f), "a failed spawn leaves nothing to confine")
}
