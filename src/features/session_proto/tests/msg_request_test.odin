package feature_session_proto_tests

// Queue payloads (msg_request.odin / codec_request.odin) and hierarchical IDs
// (54, 54#7, 54#7.3): round-trip, truncation rejection, and out-of-range checks.

import "core:testing"
import proto "../"
import ipc "../../../../packages/ipc"

@(test)
test_queue_id_parse_and_format :: proc(t: ^testing.T) {
	tid, ok := proto.queue_parse_task_id("54#7")
	testing.expect(t, ok && tid.session == 54 && tid.seq == 7)
	testing.expect_value(t, proto.queue_format_task_id(tid), "54#7")
	testing.expect_value(t, proto.queue_format_msg_id(tid, 3), "54#7.3")

	for bad in ([]string{"", "54", "54#", "#7", "0#1", "1#0", "54#7.3", "abc#1"}) {
		_, bok := proto.queue_parse_task_id(bad)
		testing.expectf(t, !bok, "task id %q must be rejected", bad)
	}

	m_tid, m_seq, has_t, mok := proto.queue_parse_msg_id("54#7.3")
	testing.expect(t, mok && has_t && m_tid.session == 54 && m_tid.seq == 7 && m_seq == 3)
	_, m_seq2, has_t2, mok2 := proto.queue_parse_msg_id("3")
	testing.expect(t, mok2 && !has_t2 && m_seq2 == 3)
	for bad in ([]string{"", "0", "54#7.", "54#7.0", ".3"}) {
		_, _, _, bok := proto.queue_parse_msg_id(bad)
		testing.expectf(t, !bok, "msg id %q must be rejected", bad)
	}
}

@(test)
test_msg_queue_roundtrips :: proc(t: ^testing.T) {
	buf: [1024]u8
	w := ipc.wire_writer(buf[:])
	proto.enc_queue_tell_req(&w, {session = 54, seq = 7, from = 2, action = .Reply, urgency = .High, timeout_ms = 5000, text = "40%"})
	r := ipc.wire_reader(ipc.wire_bytes_written(&w))
	tell := proto.dec_queue_tell_req(&r)
	testing.expect(t, ipc.wr_done(&r) && tell.session == 54 && tell.seq == 7 && tell.from == 2 && tell.action == .Reply && tell.urgency == .High && tell.text == "40%")

	w = ipc.wire_writer(buf[:])
	proto.enc_queue_tell_res(&w, {session = 54, seq = 7, msg_seq = 3, state = .Claimed, urgency = .Critical, done_result = .None})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	tres := proto.dec_queue_tell_res(&r)
	testing.expect(t, ipc.wr_done(&r) && tres.session == 54 && tres.seq == 7 && tres.msg_seq == 3 && tres.state == .Claimed && tres.urgency == .Critical)

	w = ipc.wire_writer(buf[:])
	proto.enc_queue_list_req(&w, {session = 54, filter_state = u8(proto.Queue_State.Pending), filter_urgency = u8(proto.Queue_Urgency.High)})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	lreq := proto.dec_queue_list_req(&r)
	testing.expect(t, ipc.wr_done(&r) && lreq.session == 54 && lreq.filter_state == u8(proto.Queue_State.Pending))

	summary := proto.Queue_Task_Summary{
		session = 54, seq = 7, from = 2, state = .Claimed, urgency = .High,
		claimer_session = 55, claimer_principal = "local", msg_count = 2, text = "build",
	}
	w = ipc.wire_writer(buf[:])
	proto.enc_queue_list_res(&w, {session = 54, cap = 64, max_claim = 4, tasks = {summary}})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	lres := proto.dec_queue_list_res(&r)
	testing.expect(t, ipc.wr_done(&r) && lres.cap == 64 && len(lres.tasks) == 1 && lres.tasks[0].claimer_session == 55)

	w = ipc.wire_writer(buf[:])
	proto.enc_queue_show_res(&w, {task = summary, messages = {{seq = 1, from = 2, text = "build"}, {seq = 2, from = 55, text = "40%"}}})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	sres := proto.dec_queue_show_res(&r)
	testing.expect(t, ipc.wr_done(&r) && len(sres.messages) == 2 && sres.messages[1].text == "40%")

	w = ipc.wire_writer(buf[:])
	proto.enc_queue_claim_req(&w, {session = 54, seq = 0, worker_session = 55, max_count = 4, timeout_ms = 1000, no_wait = true})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	creq := proto.dec_queue_claim_req(&r)
	testing.expect(t, ipc.wr_done(&r) && creq.worker_session == 55 && creq.max_count == 4 && creq.no_wait)

	w = ipc.wire_writer(buf[:])
	proto.enc_queue_wait_req(&w, {session = 54, seq = 7, since_msg = 1, timeout_ms = 2000, wait_for = .Reply})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	wreq := proto.dec_queue_wait_req(&r)
	testing.expect(t, ipc.wr_done(&r) && wreq.wait_for == .Reply && wreq.since_msg == 1)

	w = ipc.wire_writer(buf[:])
	proto.enc_queue_set_req(&w, {session = 54, max_claim = 2, cap = 16})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	setr := proto.dec_queue_set_req(&r)
	testing.expect(t, ipc.wr_done(&r) && setr.max_claim == 2 && setr.cap == 16)
}

@(test)
test_guest_start_roundtrips_the_auth_claim :: proc(t: ^testing.T) {
	scratch: proto.Contract_Scratch
	want := []string{"none", "touchid", "password"}
	claims := []u8{proto.AUTH_NONE, proto.AUTH_TOUCH_ID, proto.AUTH_PASSWORD}
	buf: [2048]u8
	for claim in claims {
		w := ipc.wire_writer(buf[:])
		proto.enc_guest_start(&w, {
			pid = 42, start_ns = 123, name = "agent-a",
			contract = proto.narrow_contract(false, false, true, nil, 0, false, &scratch),
			auth = claim,
		})
		r := ipc.wire_reader(ipc.wire_bytes_written(&w))
		m := proto.dec_guest_start(&r)
		testing.expect(t, ipc.wr_done(&r), "the whole guest start body was read")
		testing.expect_value(t, m.auth, claim)
		testing.expect_value(t, proto.auth_name(m.auth), want[claim])
	}
}

@(test)
test_msg_queue_rejects_truncated_and_out_of_range :: proc(t: ^testing.T) {
	buf: [512]u8
	w := ipc.wire_writer(buf[:])
	proto.enc_queue_tell_res(&w, {session = 1, seq = 1, msg_seq = 1, state = .Pending, urgency = .Normal})
	full := ipc.wire_bytes_written(&w)
	for cut in 0 ..< len(full) {
		r := ipc.wire_reader(full[:cut])
		_ = proto.dec_queue_tell_res(&r)
		testing.expect(t, !ipc.wr_done(&r), "truncated tell result rejected")
	}

	w = ipc.wire_writer(buf[:])
	ipc.ww_u32(&w, 1); ipc.ww_u32(&w, 1); ipc.ww_u32(&w, 0); ipc.ww_u8(&w, 99); ipc.ww_u8(&w, 1); ipc.ww_u32(&w, 0); ipc.ww_str(&w, "x")
	r := ipc.wire_reader(ipc.wire_bytes_written(&w))
	_ = proto.dec_queue_tell_req(&r)
	testing.expect(t, !r.ok, "out-of-range action rejected")

	w = ipc.wire_writer(buf[:])
	ipc.ww_u32(&w, 1); ipc.ww_u32(&w, proto.QUEUE_MAX_CLAIM_MAX + 1); ipc.ww_u32(&w, 10)
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	_ = proto.dec_queue_set_req(&r)
	testing.expect(t, !r.ok, "max_claim over limit rejected")
}
