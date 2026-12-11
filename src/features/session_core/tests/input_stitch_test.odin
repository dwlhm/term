package feature_session_core_tests

// While a read scrolls a full-screen program's history (a stitch), the core
// types its own keys into the program: a SEND or an ACT then would land
// between them, so both wait (FAIL Busy) until the read is done.

import "core:testing"
import core ".."
import proto "../../../../packages/session_wire"
import codec "../../../../packages/ipc/codec"

@(test)
test_input_is_busy_while_a_read_scrolls :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig make") do return
	defer rig_destroy(&r)
	i, v := rig_open(&r)
	if !testing.expect(t, v != nil, "viewer open") do return
	r.s.stitch = new(core.Stitch_State) // freed with the session
	r.s.stitch.active = true

	buf: [64]u8
	w := codec.wire_writer(buf[:])
	proto.enc_send_req(&w, {id = r.s.id, bytes = transmute([]u8)string("x")})
	ok, code := rig_request(&r, &r.peers[i], proto.MSG_SEND, codec.wire_bytes_written(&w))
	testing.expect(t, !ok, "SEND during a stitch fails")
	testing.expect_value(t, proto.Fail_Code(code), proto.Fail_Code.Busy)

	w = codec.wire_writer(buf[:])
	proto.enc_act_batch(&w, r.s.id, []proto.Act_Batch_Item{{kind = .Raw, text = "x"}})
	ok, code = rig_request(&r, &r.peers[i], proto.MSG_ACT, codec.wire_bytes_written(&w))
	testing.expect(t, !ok, "ACT during a stitch fails")
	testing.expect_value(t, proto.Fail_Code(code), proto.Fail_Code.Busy)
}
