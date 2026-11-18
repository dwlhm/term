package feature_session_core_tests

// How requests end without their answer: a deadline, a cancel, a worker that
// held one going away, a sender that stops waiting, the session ending, the
// request a chain served ending; and who may do what (grants, a full table).

import "core:testing"
import proto "../../session_proto"

// _take: worker waits in NEXT on sid and takes what sender tells it.
@(private = "file")
_take :: proc(t: ^testing.T, worker, sender: ^Cli, sid: u32, hold := true, wait := false, timeout_ms: u32 = 0, from: u32 = 0) -> u64 {
	req_next(worker, sid, hold = hold)
	testing.expect(t, req_listening(sid, 1), "the worker waits")
	req_tell(sender, {to = sid, from = from, body = "work", wait = wait, timeout_ms = timeout_ms})
	r := req_reply(sender)
	took := req_reply(worker)
	testing.expectf(t, r.result.phase == .Accepted && took.taken.id == r.result.id, "taken: %v / %v", r, took)
	return r.result.id
}

@(test)
test_request_ends_on_deadline_and_cancel :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "/bin/sleep 100"))
	worker, sender: Cli
	if !testing.expect(t, cli_conn(&worker) && cli_conn(&sender), "connected") do return
	defer cli_close(&worker)
	defer cli_close(&sender)

	id := _take(t, &worker, &sender, a, wait = true, timeout_ms = 200)
	ended := req_reply(&worker)
	testing.expectf(t, ended.kind == proto.MSG_REQUEST_ENDED && ended.ended.id == id && ended.ended.status == .Timeout, "the worker hears the timeout (%v)", ended)
	r := req_reply(&sender)
	testing.expectf(t, r.kind == proto.MSG_TELL_RESULT && r.result.status == .Timeout, "the sender too (%v)", r)

	id = _take(t, &worker, &sender, a)
	req_answer(&worker, a + 1000, id, "wrong session")
	testing.expect_value(t, req_reply(&worker).code, proto.Fail_Code.Bad_Request)
	req_cancel(&sender, id)
	testing.expect_value(t, req_reply(&sender).kind, proto.MSG_OK)
	ended = req_reply(&worker)
	testing.expectf(t, ended.kind == proto.MSG_REQUEST_ENDED && ended.ended.status == .Cancelled, "cancelled (%v)", ended)
	req_answer(&worker, a, id, "too late")
	testing.expect_value(t, req_reply(&worker).code, proto.Fail_Code.Exited)
	req_result(&sender, {id})
	r = req_reply(&sender)
	testing.expectf(t, r.result.phase == .Finished && r.result.status == .Cancelled, "its result stays for its sender (%v)", r)

}

@(test)
test_request_ends_when_a_side_goes :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "/bin/sleep 100"))
	worker, sender: Cli
	if !testing.expect(t, cli_conn(&worker) && cli_conn(&sender), "connected") do return
	defer cli_close(&worker)
	defer cli_close(&sender)
	// a worker that held it goes away
	held: Cli
	if !testing.expect(t, cli_conn(&held), "connected") do return
	id := _take(t, &held, &sender, a, hold = true)
	req_result(&sender, {id}, wait = true)
	cli_close(&held)
	r := req_reply(&sender)
	testing.expectf(t, r.result.status == .Error && r.result.text == "the worker went away", "a held request ends with its worker (%v)", r)

	// a waiting sender goes away
	gone: Cli
	if !testing.expect(t, cli_conn(&gone), "connected") do return
	id = _take(t, &worker, &gone, a, wait = true)
	cli_close(&gone)
	ended := req_reply(&worker)
	testing.expectf(t, ended.ended.id == id && ended.ended.status == .Cancelled, "the sender stopped waiting (%v)", ended)
}

@(test)
test_request_session_end_and_chains :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "/bin/sleep 100"))
	b := view_attached(v, view_sh(v, "/bin/sleep 100"))
	wa, wb, sender: Cli
	if !testing.expect(t, cli_conn(&wa) && cli_conn(&wb) && cli_conn(&sender), "connected") do return
	defer cli_close(&wa)
	defer cli_close(&wb)
	defer cli_close(&sender)

	outer := _take(t, &wa, &sender, a)
	inner := _take(t, &wb, &wa, b, from = a) // a's work asks b: it serves outer
	req_cancel(&sender, outer)
	testing.expect_value(t, req_reply(&sender).kind, proto.MSG_OK)
	_ = req_reply(&wa) // outer ended
	ended := req_reply(&wb)
	testing.expectf(t, ended.ended.id == inner && ended.ended.status == .Cancelled, "the chain unwinds (%v)", ended)

	id := _take(t, &wb, &sender, b)
	req_result(&sender, {id}, wait = true)
	req_next(&wb, b)
	testing.expect(t, req_listening(b, 1), "b's worker waits")
	testing.expect(t, cli_kill(b), "b killed")
	r := req_reply(&sender)
	testing.expectf(t, r.result.status == .Error && r.result.text == "the session ended", "what b ran ends (%v)", r)
	saw_exit := false
	for _ in 0 ..< 2 {
		f := req_reply(&wb)
		saw_exit ||= f.kind == proto.MSG_FAIL && f.code == .Exited
	}
	testing.expect(t, saw_exit, "b's waiting worker hears it ended")
	req_tell(&sender, {to = b, body = "x"})
	testing.expect_value(t, req_reply(&sender).code, proto.Fail_Code.Not_Found)
}

@(test)
test_request_grants :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "/bin/sleep 100"))
	b := view_attached(v, view_sh(v, "/bin/sleep 100"))
	observer, only_b, worker: Cli
	if !testing.expect(t, cli_conn(&observer) && cli_conn(&only_b) && cli_conn(&worker), "connected") do return
	defer cli_close(&observer)
	defer cli_close(&only_b)
	defer cli_close(&worker)
	scope_a, scope_b := [1]u32{a}, [1]u32{b}
	testing.expect(t, req_narrow(&observer, {control = false, sessions = scope_a[:]}), "observer of a")
	testing.expect(t, req_narrow(&only_b, {control = true, sessions = scope_b[:]}), "control of b only")
	req_tell(&observer, {to = a, body = "x"})
	testing.expect_value(t, req_reply(&observer).code, proto.Fail_Code.Forbidden)
	req_next(&observer, a)
	testing.expect_value(t, req_reply(&observer).code, proto.Fail_Code.Forbidden)
	req_answer(&observer, a, 1, "x")
	testing.expect_value(t, req_reply(&observer).code, proto.Fail_Code.Forbidden)
	req_next(&worker, b)
	testing.expect(t, req_listening(b, 1), "b's worker waits")
	req_tell(&only_b, {to = b, from = a, body = "x"}) // it may not speak for a
	testing.expect_value(t, req_reply(&only_b).code, proto.Fail_Code.Forbidden)
}

// The table holds CORE_MAX_REQUESTS (32); then a TELL is rejected Full.
@(test)
test_request_table_full :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "/bin/sleep 100"))
	b := view_attached(v, view_sh(v, "/bin/sleep 100"))
	worker, only_b: Cli
	if !testing.expect(t, cli_conn(&worker) && cli_conn(&only_b), "connected") do return
	defer cli_close(&worker)
	defer cli_close(&only_b)
	req_next(&worker, b)
	// (a connection keeps at most 32 requests open: two workers wait)
	more: Cli
	if !testing.expect(t, cli_conn(&more), "connected") do return
	defer cli_close(&more)
	for i in 0 ..< 32 do req_next(&worker if i < 16 else &more, a)
	testing.expect(t, req_listening(a, 32) && req_listening(b, 1), "workers wait")
	full := false
	for _ in 0 ..< 33 {
		req_tell(&only_b, {to = b, body = "x"}) // b's one worker, then Busy
		_ = req_reply(&only_b)
	}
	sender: Cli
	if !testing.expect(t, cli_conn(&sender), "connected") do return
	defer cli_close(&sender)
	for _ in 0 ..< 33 {
		req_tell(&sender, {to = a, body = "x"})
		r := req_reply(&sender)
		full ||= r.result.reject == .Full
	}
	testing.expect(t, full, "a full table rejects")
}
