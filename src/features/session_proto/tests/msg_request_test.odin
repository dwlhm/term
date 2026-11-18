package feature_session_proto_tests

// Request payloads (msg_request.odin): each round-trips, a truncated one
// never decodes, and out-of-range enums or id counts are rejected.

import "core:testing"
import proto "../"
import ipc "../../../platform/ipc"

@(test)
test_msg_request_roundtrips :: proc(t: ^testing.T) {
	buf: [512]u8
	w := ipc.wire_writer(buf[:])
	proto.enc_tell_req(&w, {to = 2, from = 1, timeout_ms = 500, parent = 7, wait = true, body = "do it"})
	r := ipc.wire_reader(ipc.wire_bytes_written(&w))
	tell := proto.dec_tell_req(&r)
	testing.expect(t, ipc.wr_done(&r) && tell.to == 2 && tell.from == 1 && tell.timeout_ms == 500 && tell.parent == 7 && tell.wait && tell.body == "do it")

	w = ipc.wire_writer(buf[:])
	proto.enc_tell_result(&w, {id = 9, phase = .Finished, status = .Failed, from = 1, to = 2, progress = "p", text = "t"})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	res := proto.dec_tell_result(&r)
	testing.expect(t, ipc.wr_done(&r) && res.id == 9 && res.phase == .Finished && res.status == .Failed && res.progress == "p" && res.text == "t")

	w = ipc.wire_writer(buf[:])
	proto.enc_next_req(&w, {sid = 4, timeout_ms = 10, hold = true})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	next := proto.dec_next_req(&r)
	testing.expect(t, ipc.wr_done(&r) && next.sid == 4 && next.timeout_ms == 10 && next.hold)

	w = ipc.wire_writer(buf[:])
	proto.enc_answer(&w, {sid = 4, id = 9, failed = true, text = "no"})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	ans := proto.dec_answer(&r)
	testing.expect(t, ipc.wr_done(&r) && ans.sid == 4 && ans.id == 9 && ans.failed && ans.text == "no")

	m := proto.Result_Request{wait = true, follow = true, timeout_ms = 3, n_ids = 2}
	m.ids[0], m.ids[1] = 5, 6
	w = ipc.wire_writer(buf[:])
	proto.enc_result_req(&w, m)
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	got := proto.dec_result_req(&r)
	testing.expect(t, ipc.wr_done(&r) && got.wait && got.follow && got.n_ids == 2 && got.ids[1] == 6)

	w = ipc.wire_writer(buf[:])
	proto.enc_unlisten(&w, {sid = 4, req = 12})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	un := proto.dec_unlisten(&r)
	testing.expect(t, ipc.wr_done(&r) && un.sid == 4 && un.req == 12)

	w = ipc.wire_writer(buf[:])
	proto.enc_request_ended(&w, {sid = 4, id = 9, status = .Timeout})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	ended := proto.dec_request_ended(&r)
	testing.expect(t, ipc.wr_done(&r) && ended.sid == 4 && ended.id == 9 && ended.status == .Timeout)
}

@(test)
test_msg_request_rejects_truncated_and_out_of_range :: proc(t: ^testing.T) {
	buf: [512]u8
	w := ipc.wire_writer(buf[:])
	proto.enc_tell_result(&w, {id = 1, phase = .Accepted, text = "x"})
	full := ipc.wire_bytes_written(&w)
	for cut in 0 ..< len(full) {
		r := ipc.wire_reader(full[:cut])
		_ = proto.dec_tell_result(&r)
		testing.expect(t, !ipc.wr_done(&r), "a truncated result never decodes")
	}
	bad := [?]u8{1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
	bad[8] = 0 // phase 0 is not a phase
	r := ipc.wire_reader(bad[:])
	_ = proto.dec_tell_result(&r)
	testing.expect(t, !r.ok, "phase 0 rejected")
	bad[8], bad[10] = u8(proto.Tell_Phase.Finished), 200 // status out of range
	r = ipc.wire_reader(bad[:])
	_ = proto.dec_tell_result(&r)
	testing.expect(t, !r.ok, "status out of range rejected")

	for n in ([]u32{0, proto.RESULT_MAX_IDS + 1}) {
		w = ipc.wire_writer(buf[:])
		ipc.ww_bool(&w, false); ipc.ww_bool(&w, false); ipc.ww_u32(&w, 0); ipc.ww_u32(&w, n)
		for _ in 0 ..< n do ipc.ww_u64(&w, 1)
		r = ipc.wire_reader(ipc.wire_bytes_written(&w))
		_ = proto.dec_result_req(&r)
		testing.expectf(t, !r.ok, "a RESULT naming %d ids is rejected", n)
	}
	w = ipc.wire_writer(buf[:])
	ipc.ww_u32(&w, 1); ipc.ww_u64(&w, 1); ipc.ww_u8(&w, 99)
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	_ = proto.dec_request_ended(&r)
	testing.expect(t, !r.ok, "an ended status out of range is rejected")
}
