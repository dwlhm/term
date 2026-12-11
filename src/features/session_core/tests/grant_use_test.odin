package feature_session_core_tests

import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import core ".."
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import ss "../../../../packages/state_sync"
import ipc "../../../../packages/ipc"
import pi "../../../platform/procinfo"
import codec "../../../../packages/ipc/codec"

@(private = "file")
_open_viewer :: proc(r: ^Rig) -> (int, ^core.Core_Viewer) {
	i := r.n
	r.n += 1
	Open :: struct { c: ^ipc.Client, err: ipc.Error, done: bool }
	o := Open{c = &r.peers[i]}
	th := thread.create_and_start_with_poly_data(&o, proc(o: ^Open) {
		o.err = rt.session_open(o.c, .Viewer, false)
		sync.atomic_store(&o.done, true)
	})
	for !sync.atomic_load(&o.done) do rig_pump(r)
	thread.join(th); thread.destroy(th)
	return i, &r.c.viewers[i]
}

@(private = "file")
_send_req :: proc(r: ^Rig, cli: ^ipc.Client, kind: u8, payload: []u8) -> (bool, u8) {
	tk, err := ipc.client_start(cli, kind, payload)
	if err.kind != .None do return false, 0
	for {
		rig_pump(r)
		ev, perr := ipc.client_poll(cli, 50 * time.Millisecond)
		if la, ok := ev.(ipc.Late_Answer); ok && la.ticket == tk {
			return la.err.kind == .None, la.err.code
		}
		if perr.kind != .None && perr.kind != .Timeout do return false, 0
	}
}

@(test)
test_grant_use_spawn_max :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i, v := _open_viewer(&r)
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

	ok1, code1 := _send_req(&r, &r.peers[i], proto.MSG_CREATE, payload)
	testing.expect(t, !ok1 && code1 == u8(proto.Fail_Code.Spawn_Failed), "first spawn passed grant check (failed later at spawn runner)")
	testing.expect(t, v.used_counts[.Spawn] == 1, "used_counts[.Spawn] is 1")

	ok2, code2 := _send_req(&r, &r.peers[i], proto.MSG_CREATE, payload)
	testing.expect(t, !ok2 && code2 == u8(proto.Fail_Code.Forbidden), "second spawn Forbidden under max=1")
	testing.expect(t, v.used_counts[.Spawn] == 1, "rejected request does not consume grant use")
}

@(test)
test_grant_use_expiry_once :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i, v := _open_viewer(&r)
	v.contract = {}
	v.contract.act = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Once, local_only = true}}}
	v.contract.observe = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited, local_only = true}}}

	b_send: [16]u8
	w_send := codec.wire_writer(b_send[:])
	codec.ww_u32(&w_send, 1)
	send_payload := codec.wire_bytes_written(&w_send)

	ok1, _ := _send_req(&r, &r.peers[i], proto.MSG_SEND, send_payload)
	testing.expect(t, ok1, "first MSG_SEND allowed under once")
	testing.expect(t, v.used_counts[.Act] == 1, "used_counts[.Act] is 1")

	ok2, code2 := _send_req(&r, &r.peers[i], proto.MSG_SEND, send_payload)
	testing.expect(t, !ok2 && code2 == u8(proto.Fail_Code.Forbidden), "second MSG_SEND Forbidden under once")
	testing.expect(t, v.used_counts[.Act] == 1, "used_counts[.Act] stays 1 after rejection")

	b_read: [16]u8
	w_read := codec.wire_writer(b_read[:])
	proto.enc_read_req(&w_read, {id = 1})
	ok_obs, _ := _send_req(&r, &r.peers[i], proto.MSG_READ, codec.wire_bytes_written(&w_read))
	testing.expect(t, ok_obs, "observe class unaffected by act once expiry")
	testing.expect(t, v.used_counts[.Observe] == 1, "used_counts[.Observe] is 1")
}

@(test)
test_grant_use_instance_and_reset :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i, v := _open_viewer(&r)
	v.contract = {}
	v.contract.act = {omitted = false, rule = {sessions = {any = true}, expiry = {use_limit = .Instance, local_only = true}}}

	b_send: [16]u8
	w_send := codec.wire_writer(b_send[:])
	codec.ww_u32(&w_send, 1)
	send_payload := codec.wire_bytes_written(&w_send)

	ok1, _ := _send_req(&r, &r.peers[i], proto.MSG_SEND, send_payload)
	ok2, _ := _send_req(&r, &r.peers[i], proto.MSG_SEND, send_payload)
	testing.expect(t, ok1 && ok2, "instance allows repeated uses")
	testing.expect(t, v.used_counts[.Act] == 2, "used_counts[.Act] is 2")

	// Reset on reuse
	ipc.client_close(&r.peers[i])
	for v.used do rig_pump(&r)
	testing.expect(t, !v.used, "viewer dropped")
	r.n -= 1
	i_new, v_new := _open_viewer(&r)
	testing.expect(t, i_new == 0 && v_new.used, "slot reused")
	for cls in proto.Grant_Class do testing.expectf(t, v_new.used_counts[cls] == 0, "count for %v is 0", cls)
}

@(test)
test_attach_channel_grant_use :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i0, v0 := _open_viewer(&r)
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
	testing.expect(t, a0.used && !a0.observe, "attach 0 ready")
	testing.expect(t, v0.used_counts[.Act] == 0, "act used count 0 before first input")

	// First typing on channel 0 -> consumes Act once
	testing.expect(t, core.core_attach_allows(r.c, s, a0, .Act), "first act allowed on attach 0")
	testing.expect(t, v0.used_counts[.Act] == 1, "used_counts[.Act] is 1")

	// Repeated typing on same attach channel allowed (counted once per channel)
	testing.expect(t, core.core_attach_allows(r.c, s, a0, .Act), "subsequent act on same channel allowed")
	testing.expect(t, v0.used_counts[.Act] == 1, "used_counts[.Act] stays 1")

	// Second attach channel for same viewer rejected for Act under once (contract still intact)
	a1 := &s.attaches[1]
	a1^ = {used = true, peer = v0.peer, channel = 99, size = {cols = 80, rows = 24}}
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
	i0, v0 := _open_viewer(&r)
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
	testing.expect(t, a0.used && !a0.observe, "attach 0 ready")
	testing.expect(t, core.core_attach_allows(r.c, s, a0, .Act), "first typing allowed within duration")

	r.c.clock.mono_ns += i64(150 * time.Millisecond) // past the 100 ms grant
	testing.expect(t, !core.core_attach_allows(r.c, s, a0, .Act), "typing on same channel rejected after duration expired")
}

// A guest's uses are its own, whichever connection spends them: two links
// from one guest's tree (`termctl guest --layout` opens one per line) share
// a spawn max of 1.
@(test)
test_grant_uses_are_counted_per_guest_not_per_connection :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	i, v1 := _open_viewer(&r)
	j, v2 := _open_viewer(&r)
	self := i32(posix.getpid())
	_, start_ns, _ := pi.proc_info(self)
	k := proto.Contract{
		spawn   = {rule = {max = {present = true, limit = 1}, expiry = {use_limit = .Unlimited}}},
		observe = {omitted = true}, act = {omitted = true}, kill = {omitted = true}, shape = {omitted = true},
	}
	owner := core.Core_Viewer{guest_kind = .Local, local = true}
	_, err := core.core_guest_add(&r.c.guests, {self, start_ns}, "agent", &owner, k, 0)
	if !testing.expect_value(t, err, core.Guest_Add_Error.None) do return
	v1.pid, v2.pid = self, self
	core.core_guest_join(&r.c.guests, v1)
	core.core_guest_join(&r.c.guests, v2)
	if !testing.expect(t, v1.guest != 0 && v1.guest == v2.guest, "both links joined through the guest") do return

	spec: proto.Spawn_Msg
	spec.argv[0], spec.argc, spec.cols, spec.rows = "/bin/true", 1, 80, 24
	b: [256]u8
	w := codec.wire_writer(b[:])
	proto.enc_spawn(&w, &spec)
	payload := codec.wire_bytes_written(&w)
	_, code1 := _send_req(&r, &r.peers[i], proto.MSG_CREATE, payload)
	testing.expect(t, code1 != u8(proto.Fail_Code.Forbidden), "the first link spends the guest's one spawn")
	_, code2 := _send_req(&r, &r.peers[j], proto.MSG_CREATE, payload)
	testing.expect_value(t, proto.Fail_Code(code2), proto.Fail_Code.Forbidden)
}
