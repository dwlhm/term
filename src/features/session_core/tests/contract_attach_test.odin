package feature_session_core_tests

import "core:testing"
import core ".."
import proto "../../session_proto"
import ipc "../../../platform/ipc"

@(test)
test_attach_contract_permissions :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	// r.peers[0] is attached to session 1 as a viewer
	s := r.s
	testing.expect(t, s != nil, "session exists")
	a := &s.attaches[0]
	testing.expect(t, a.used, "attach used")

	v := core.core_viewer_of(r.c, a.peer)
	testing.expect(t, v != nil, "viewer found")

	// 1. Observer-only contract (Observe allowed, Act omitted, Shape omitted)
	v.contract = {}
	v.contract.observe = {
		omitted = false,
		rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}},
	}
	testing.expect(t, !core.core_attach_allows(r.c, s, a, .Act), "observer cannot act")
	testing.expect(t, !core.core_attach_allows(r.c, s, a, .Shape), "observer cannot shape")

	// Verify takeover ignored
	s.lease = {used = true, owner_len = copy(s.lease.owner_buf[:], "test_lease")}
	f_takeover := ipc.Stream_Input{peer = a.peer, channel = a.channel, kind = proto.MSG_V_TAKEOVER}
	core.core_attach_input(r.c, f_takeover)
	testing.expect(t, s.lease.used, "observer cannot takeover lease")

	// Verify resize ignored
	s.size = {cols = 80, rows = 24}
	a.size = {cols = 80, rows = 24}
	b_resize: [8]u8
	w_resize := ipc.wire_writer(b_resize[:])
	proto.enc_size(&w_resize, {cols = 120, rows = 40})
	f_resize := ipc.Stream_Input{peer = a.peer, channel = a.channel, kind = proto.MSG_V_RESIZE, body = ipc.wire_bytes_written(&w_resize)}
	core.core_attach_input(r.c, f_resize)
	testing.expect(t, a.size.cols == 80 && a.size.rows == 24, "observer resize ignored")

	// 2. Act without Shape contract
	v.contract.act = {
		omitted = false,
		rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}},
	}
	a.observe = false
	testing.expect(t, core.core_attach_allows(r.c, s, a, .Act), "act allowed")
	testing.expect(t, !core.core_attach_allows(r.c, s, a, .Shape), "shape still denied")

	// Takeover should succeed now
	core.core_attach_input(r.c, f_takeover)
	testing.expect(t, !s.lease.used, "act contract can takeover lease")

	// Resize should still be ignored
	core.core_attach_input(r.c, f_resize)
	testing.expect(t, a.size.cols == 80 && a.size.rows == 24, "resize still ignored without shape")
}
