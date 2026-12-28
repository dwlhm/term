package feature_session_core_tests

import "core:sys/posix"
import "core:testing"
import "core:time"
import core ".."
import proto "../../../../packages/session_wire"
import ss "../../../../packages/state_sync"
import ipc "../../../../packages/ipc"
import pi "../../../platform/procinfo"
import codec "../../../../packages/ipc/codec"

@(test)
test_grant_use_spawn_max :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i, v := rig_open(&r)
	v.contract = {}
	v.contract.spawn = {
		omitted = false,
		rule = {max = {present = true, limit = 1}, expiry = {use_limit = .Unlimited, local_only = true}},
	}
	spec: proto.Spawn_Msg
	spec.argv[0], spec.argc, spec.cols, spec.rows = "/bin/true", 1, 80, 24
	b_sp: [256]u8
	w_sp := codec.wire_writer(b_sp[:])
	proto.enc_spawn(&w_sp, &spec)
	payload := codec.wire_bytes_written(&w_sp)

	ok1, code1 := rig_request(&r, &r.peers[i], proto.MSG_CREATE, payload)
	testing.expect(t, !ok1 && code1 == u8(proto.Fail_Code.Spawn_Failed), "first spawn passed grant check (failed later at spawn runner)")
	testing.expect(t, v.used_counts[.Spawn] == 1, "used_counts[.Spawn] is 1")

	ok2, code2 := rig_request(&r, &r.peers[i], proto.MSG_CREATE, payload)
	testing.expect(t, !ok2 && code2 == u8(proto.Fail_Code.Forbidden), "second spawn Forbidden under max=1")
	testing.expect(t, v.used_counts[.Spawn] == 1, "rejected request does not consume grant use")
}

@(test)
test_grant_use_expiry_once :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i, v := rig_open(&r)
	v.contract = {}
	v.contract.act = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Once, local_only = true}}}
	v.contract.observe = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited, local_only = true}}}

	b_send: [16]u8
	w_send := codec.wire_writer(b_send[:])
	codec.ww_u32(&w_send, 1)
	send_payload := codec.wire_bytes_written(&w_send)

	ok1, _ := rig_request(&r, &r.peers[i], proto.MSG_SEND, send_payload)
	testing.expect(t, ok1, "first MSG_SEND allowed under once")
	testing.expect(t, v.used_counts[.Act] == 1, "used_counts[.Act] is 1")

	ok2, code2 := rig_request(&r, &r.peers[i], proto.MSG_SEND, send_payload)
	testing.expect(t, !ok2 && code2 == u8(proto.Fail_Code.Forbidden), "second MSG_SEND Forbidden under once")
	testing.expect(t, v.used_counts[.Act] == 1, "used_counts[.Act] stays 1 after rejection")

	b_read: [16]u8
	w_read := codec.wire_writer(b_read[:])
	proto.enc_read_req(&w_read, {id = 1})
	ok_obs, _ := rig_request(&r, &r.peers[i], proto.MSG_READ, codec.wire_bytes_written(&w_read))
	testing.expect(t, ok_obs, "observe class unaffected by act once expiry")
	testing.expect(t, v.used_counts[.Observe] == 1, "used_counts[.Observe] is 1")
}

@(test)
test_grant_use_instance_and_reset :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i, v := rig_open(&r)
	v.contract = {}
	v.contract.act = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Instance, local_only = true}}}

	b_send: [16]u8
	w_send := codec.wire_writer(b_send[:])
	codec.ww_u32(&w_send, 1)
	send_payload := codec.wire_bytes_written(&w_send)

	ok1, _ := rig_request(&r, &r.peers[i], proto.MSG_SEND, send_payload)
	ok2, _ := rig_request(&r, &r.peers[i], proto.MSG_SEND, send_payload)
	testing.expect(t, ok1 && ok2, "instance allows repeated uses")
	testing.expect(t, v.used_counts[.Act] == 2, "used_counts[.Act] is 2")

	// Reset on reuse
	ipc.client_close(&r.peers[i])
	for v.used do rig_pump(&r)
	testing.expect(t, !v.used, "viewer dropped")
	r.n -= 1
	i_new, v_new := rig_open(&r)
	testing.expect(t, i_new == 0 && v_new.used, "slot reused")
	for cls in proto.Grant_Class do testing.expectf(t, v_new.used_counts[cls] == 0, "count for %v is 0", cls)
}

@(test)
test_attach_channel_grant_use :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i0, v0 := rig_open(&r)
	s := r.s
	v0.contract = {}
	v0.contract.act = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Once, local_only = true}}}
	v0.contract.observe = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited, local_only = true}}}

	b_att: [64]u8
	w_att := codec.wire_writer(b_att[:])
	proto.enc_attach(&w_att, {id = s.id, size = {cols = 80, rows = 24}, caps = transmute(u64)ss.Caps{.State_Sync, .Semantic_Input}, model = ss.model_pack(ss.MODEL_VERSION)})
	tk, err := ipc.client_start(&r.peers[i0], proto.MSG_ATTACH, codec.wire_bytes_written(&w_att))
	for err.kind == .None {
		rig_pump(&r)
		ev, perr := ipc.client_poll(&r.peers[i0], 50 * time.Millisecond)
		if la, ok := ev.(ipc.Late_Answer); ok && la.ticket == tk do break
		if perr.kind != .None && perr.kind != .Timeout do break
	}

	a0 := &s.attaches[0]
	testing.expect(t, a0.used && !core.core_attach_observes(r.c, a0), "attach 0 ready")
	testing.expect(t, v0.used_counts[.Act] == 0, "act used count 0 before first input")

	// First typing on channel 0 -> consumes Act once
	testing.expect(t, core.core_attach_allows(r.c, s, a0, .Act), "first act allowed on attach 0")
	testing.expect(t, v0.used_counts[.Act] == 1, "used_counts[.Act] is 1")

	// Repeated typing on same attach channel allowed (counted once per channel)
	testing.expect(t, core.core_attach_allows(r.c, s, a0, .Act), "subsequent act on same channel allowed")
	testing.expect(t, v0.used_counts[.Act] == 1, "used_counts[.Act] stays 1")

	// Second attach channel for same viewer rejected for Act under once (contract still intact)
	a1 := &s.attaches[1]
	a1^ = {used = true, peer = v0.peer, channel = 99}
	testing.expect(t, !core.core_attach_allows(r.c, s, a1, .Act), "second attach channel rejected for Act under once")
	testing.expect(t, v0.used_counts[.Act] == 1, "used_counts stays 1 after reject")

	// Now empty contract -> channel 0 rejected as well
	v0.contract = {}
	testing.expect(t, !core.core_attach_allows(r.c, s, a0, .Act), "act rejected after contract emptied")
}

@(test)
test_attach_channel_duration_expiry :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i0, v0 := rig_open(&r)
	s := r.s
	v0.contract = {}
	v0.contract.act = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited, duration = 100 * time.Millisecond, local_only = true}}}
	v0.contract.observe = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited, local_only = true}}}

	b_att: [64]u8
	w_att := codec.wire_writer(b_att[:])
	proto.enc_attach(&w_att, {id = s.id, size = {cols = 80, rows = 24}, caps = transmute(u64)ss.Caps{.State_Sync, .Semantic_Input}, model = ss.model_pack(ss.MODEL_VERSION)})
	tk, err := ipc.client_start(&r.peers[i0], proto.MSG_ATTACH, codec.wire_bytes_written(&w_att))
	for err.kind == .None {
		rig_pump(&r)
		ev, perr := ipc.client_poll(&r.peers[i0], 50 * time.Millisecond)
		if la, ok := ev.(ipc.Late_Answer); ok && la.ticket == tk do break
		if perr.kind != .None && perr.kind != .Timeout do break
	}

	a0 := &s.attaches[0]
	testing.expect(t, a0.used && !core.core_attach_observes(r.c, a0), "attach 0 ready")
	testing.expect(t, core.core_attach_allows(r.c, s, a0, .Act), "first typing allowed within duration")

	r.c.clock.mono_ns += i64(150 * time.Millisecond) // past the 100 ms grant
	testing.expect(t, !core.core_attach_allows(r.c, s, a0, .Act), "typing on same channel rejected after duration expired")
}

// A confinement's uses are its own, whichever connection spends them: two
// links from one confined session's processes share a spawn max of 1.
@(test)
test_grant_uses_are_counted_per_confinement_not_per_connection :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i, v1 := rig_open(&r)
	j, v2 := rig_open(&r)
	self := i32(posix.getpid())
	sid, _ := pi.proc_sid(self)
	k := proto.Contract{
		spawn   = {rule = {max = {present = true, limit = 1}, expiry = {use_limit = .Unlimited}}},
		observe = {omitted = true}, act = {omitted = true}, kill = {omitted = true}, shape = {omitted = true},
	}
	owner := core.Core_Viewer{guest_kind = .Local, local = true}
	g, err := core.core_confine_add(&r.c.confines, 1, "agent", &owner, k, 0)
	if !testing.expect_value(t, err, core.Confine_Add_Error.None) do return
	g.sid = sid // the test's own POSIX session stands for the confined session's
	v1.pid, v2.pid = self, self
	core.core_confine_join(&r.c.confines, v1)
	core.core_confine_join(&r.c.confines, v2)
	if !testing.expect(t, v1.confine != 0 && v1.confine == v2.confine, "both links joined through the confinement") do return

	spec: proto.Spawn_Msg
	spec.argv[0], spec.argc, spec.cols, spec.rows = "/bin/true", 1, 80, 24
	b: [256]u8
	w := codec.wire_writer(b[:])
	proto.enc_spawn(&w, &spec)
	payload := codec.wire_bytes_written(&w)
	_, code1 := rig_request(&r, &r.peers[i], proto.MSG_CREATE, payload)
	testing.expect(t, code1 != u8(proto.Fail_Code.Forbidden), "the first link spends the confinement's one spawn")
	_, code2 := rig_request(&r, &r.peers[j], proto.MSG_CREATE, payload)
	testing.expect_value(t, proto.Fail_Code(code2), proto.Fail_Code.Forbidden)
}

// NARROW grant uses are shared per named principal across connections (not
// reset on each new connection), while another principal has its own quota.
@(test)
test_narrow_grant_uses_are_counted_per_principal_not_per_connection :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)

	narrow_as :: proc(t: ^testing.T, r: ^Rig, idx: int, name: string) {
		k := proto.Contract{
			spawn   = {rule = {max = {present = true, limit = 1}, expiry = {use_limit = .Unlimited}}},
			observe = {omitted = true},
			act     = {rule = {sessions = {any = true}, expiry = {use_limit = .Once}}},
			kill    = {omitted = true},
			shape   = {omitted = true},
		}
		nb: [4096]u8
		nw := codec.wire_writer(nb[:])
		proto.enc_narrow(&nw, {contract = k, principal = name, remote = true})
		ok, code := rig_request(r, &r.peers[idx], proto.MSG_NARROW, codec.wire_bytes_written(&nw))
		testing.expectf(t, ok, "narrow as %s succeeded (code=%d)", name, code)
	}

	spec: proto.Spawn_Msg
	spec.argv[0], spec.argc, spec.cols, spec.rows = "/bin/true", 1, 80, 24
	b_sp: [256]u8
	w_sp := codec.wire_writer(b_sp[:])
	proto.enc_spawn(&w_sp, &spec)
	spawn_payload := codec.wire_bytes_written(&w_sp)

	b_send: [16]u8
	w_send := codec.wire_writer(b_send[:])
	codec.ww_u32(&w_send, 1)
	send_payload := codec.wire_bytes_written(&w_send)

	i1, _ := rig_open(&r)
	i2, v2 := rig_open(&r)
	narrow_as(t, &r, i1, "peer:box")
	narrow_as(t, &r, i2, "peer:box")

	// Connection 1 spends peer:box's one spawn and one act.
	_, c1_sp := rig_request(&r, &r.peers[i1], proto.MSG_CREATE, spawn_payload)
	testing.expect(t, c1_sp != u8(proto.Fail_Code.Forbidden), "conn 1 spends peer:box spawn")
	ok1_act, _ := rig_request(&r, &r.peers[i1], proto.MSG_SEND, send_payload)
	testing.expect(t, ok1_act, "conn 1 spends peer:box once act")

	// Connection 2 for the same principal peer:box is Forbidden for both.
	_, c2_sp := rig_request(&r, &r.peers[i2], proto.MSG_CREATE, spawn_payload)
	testing.expect_value(t, proto.Fail_Code(c2_sp), proto.Fail_Code.Forbidden)
	ok2_act, c2_act := rig_request(&r, &r.peers[i2], proto.MSG_SEND, send_payload)
	testing.expect(t, !ok2_act && proto.Fail_Code(c2_act) == .Forbidden, "conn 2 forbidden under peer:box once act")

	// Close connection 2 and open a fresh connection as peer:other: independent quota.
	ipc.client_close(&r.peers[i2])
	for v2.used do rig_pump(&r)
	r.n -= 1
	i3, _ := rig_open(&r)
	narrow_as(t, &r, i3, "peer:other")
	_, c3_sp := rig_request(&r, &r.peers[i3], proto.MSG_CREATE, spawn_payload)
	testing.expect(t, c3_sp != u8(proto.Fail_Code.Forbidden), "peer:other has independent spawn quota")
	ok3_act, _ := rig_request(&r, &r.peers[i3], proto.MSG_SEND, send_payload)
	testing.expect(t, ok3_act, "peer:other has independent act quota")
}
