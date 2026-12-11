package feature_session_core_tests

import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import core ".."
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import ss "../../../../packages/state_sync"
import wire "../../../../packages/state_sync/wire"
import ipc "../../../../packages/ipc"
import hl "../../../../packages/headless"
import codec "../../../../packages/ipc/codec"

@(test)
test_attach_contract_permissions :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)

	// Step 1: Client opens via rt.session_open so it is accepted as a Viewer on the core Server.
	i := r.n
	r.n += 1
	Open :: struct { c: ^ipc.Client, err: ipc.Error, done: bool }
	o := Open{c = &r.peers[i]}
	th := thread.create_and_start_with_poly_data(&o, proc(o: ^Open) {
		o.err = rt.session_open(o.c, .Viewer, false)
		sync.atomic_store(&o.done, true)
	})
	for !sync.atomic_load(&o.done) do rig_pump(&r)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, o.err.kind == .None, "client opened")

	s := r.s
	testing.expect(t, s != nil, "session exists")

	// The joined viewer is in r.c.viewers
	var_v: ^core.Core_Viewer
	for &cand in r.c.viewers {
		if cand.used {
			var_v = &cand
			break
		}
	}
	testing.expect(t, var_v != nil, "viewer record found")
	v := var_v

	// (1) Install observe-only contract BEFORE attach (real attach path)
	v.contract = {}
	v.contract.observe = {
		omitted = false,
		rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited, local_only = true}},
	}

	// Now attach through real attach request path with State_Sync caps and valid model
	b_att: [64]u8
	w_att := codec.wire_writer(b_att[:])
	proto.enc_attach(&w_att, {
		id = s.id,
		size = {cols = 80, rows = 24},
		caps = transmute(u64)ss.Caps{.State_Sync, .Semantic_Input},
		model = ss.model_pack(ss.MODEL_VERSION),
	})
	tk, err := ipc.client_start(&r.peers[i], proto.MSG_ATTACH, codec.wire_bytes_written(&w_att))
	testing.expect(t, err.kind == .None, "attach started")

	attached := false
	for err.kind == .None {
		rig_pump(&r)
		ev, perr := ipc.client_poll(&r.peers[i], 50 * time.Millisecond)
		if la, ok := ev.(ipc.Late_Answer); ok && la.ticket == tk {
			attached = (la.err.kind == .None)
			break
		}
		if perr.kind != .None && perr.kind != .Timeout do break
	}
	testing.expect(t, attached, "client attached")

	// Prove that a.observe == true automatically from contract without setting it manually
	a := &s.attaches[0]
	testing.expect(t, a.used, "attach used")
	testing.expect(t, core.core_attach_observes(r.c, a), "a.observe must be true for observe-only contract")

	// Takeover and direct MSG_V_RESIZE ignored under observer contract
	lessee := r.c.next_client // an id no viewer gets
	r.c.next_client += 1
	testing.expect(t, hl.lease_acquire(s.sess, lessee, "test_lease") == .None, "leased")
	f_takeover := ipc.Stream_Input{peer = a.peer, channel = a.channel, kind = proto.MSG_V_TAKEOVER}
	core.core_attach_input(r.c, f_takeover)
	testing.expect(t, hl.lease_held(s.sess), "observer cannot takeover lease")

	ea := core.core_attach_engine(r.c, a)
	s.sess.size = {cols = 80, rows = 24}
	ea.size = {cols = 80, rows = 24}
	b_resize: [8]u8
	w_resize := codec.wire_writer(b_resize[:])
	proto.enc_size(&w_resize, {cols = 120, rows = 40})
	f_resize := ipc.Stream_Input{peer = a.peer, channel = a.channel, kind = proto.MSG_V_RESIZE, body = codec.wire_bytes_written(&w_resize)}
	core.core_attach_input(r.c, f_resize)
	testing.expect(t, ea.size.cols == 80 && ea.size.rows == 24, "observer resize ignored")

	// (2) test MSG_V_EVENT input ketik lewat core_sync_input ditolak untuk observe-only dan diterima untuk act.
	// We test with a.observe = false to verify that contract gating alone in core_sync_input gates typing!
	msg_raw := make([dynamic]u8, context.temp_allocator)
	wire.encode_input(ss.Raw_Input{bytes = transmute([]u8)string("OBSERVE_KEY\r")}, 0, &msg_raw)
	f_event := ipc.Stream_Input{peer = a.peer, channel = a.channel, kind = proto.MSG_V_EVENT, body = msg_raw[:]}

	ea.observe = false
	// Contract currently only has observe rule, act is omitted
	testing.expect(t, !core.core_attach_allows(r.c, s, a, .Act), "act not allowed in contract")
	core.core_sync_input(r.c, s, a, f_event)
	testing.expectf(t, len(s.sess.lease.held) == 0, "observe-only contract cannot type even if a.observe=false (held: %d)", len(s.sess.lease.held))

	// Now grant act contract
	v.contract.act = {
		omitted = false,
		rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited, local_only = true}},
	}
	testing.expect(t, core.core_attach_allows(r.c, s, a, .Act), "act now allowed in contract")
	core.core_sync_input(r.c, s, a, f_event)
	testing.expectf(t, len(s.sess.lease.held) > 0, "act contract can type (held: %d)", len(s.sess.lease.held))

	// Takeover should succeed now under act
	core.core_attach_input(r.c, f_takeover)
	testing.expect(t, !hl.lease_held(s.sess), "act contract can takeover lease")

	// (3) test ss.Resize_Input lewat V_EVENT ditolak tanpa shape
	msg_resize := make([dynamic]u8, context.temp_allocator)
	wire.encode_input(ss.Resize_Input{cols = 120, rows = 40}, 0, &msg_resize)
	f_resize_event := ipc.Stream_Input{peer = a.peer, channel = a.channel, kind = proto.MSG_V_EVENT, body = msg_resize[:]}

	core.core_sync_input(r.c, s, a, f_resize_event)
	testing.expect(t, ea.size.cols == 80 && ea.size.rows == 24, "Resize_Input rejected without shape")

	// Grant shape contract
	v.contract.shape = {
		omitted = false,
		rule = {sessions = {any = true}, expiry = {use_limit = .Unlimited, local_only = true}},
	}
	core.core_sync_input(r.c, s, a, f_resize_event)
	testing.expect(t, ea.size.cols == 120 && ea.size.rows == 40, "Resize_Input accepted with shape")
}
