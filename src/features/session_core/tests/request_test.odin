package feature_session_core_tests

// Requests: a worker of a session takes one, reports progress and answers;
// the sender hears each step and the result once; a target with no worker
// rejects at once; and what a request carries cannot act on a terminal.

import "core:testing"
import proto "../../session_proto"

@(test)
test_request_a_worker_takes_reports_and_answers :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "/bin/sleep 100"))
	worker, sender: Cli
	if !testing.expect(t, cli_conn(&worker) && cli_conn(&sender), "connected") do return
	defer cli_close(&worker)
	defer cli_close(&sender)

	req_tell(&sender, {to = a, body = "hello"})
	r := req_reply(&sender)
	testing.expectf(t, r.kind == proto.MSG_TELL_RESULT && r.result.phase == .Rejected && r.result.reject == .Not_Listening, "no worker: rejected at once (%v)", r)
	req_next(&worker, a, hold = true)
	testing.expect_value(t, req_row(a, 1, 0).listening, 1)
	req_tell(&sender, {to = a, body = " \t\n "})
	r = req_reply(&sender)
	testing.expectf(t, r.result.reject == .Empty, "empty (%v)", r)
	_tell_take_answer(t, &worker, &sender, a)
}

// _tell_take_answer: a waiting TELL, taken, followed, answered, read once.
@(private = "file")
_tell_take_answer :: proc(t: ^testing.T, worker, sender: ^Cli, a: u32) {
	req_tell(sender, {to = a, body = "do\x1b[31m it\nnow", wait = true})
	r := req_reply(sender)
	testing.expectf(t, r.kind == proto.MSG_TELL_PROGRESS && r.result.phase == .Accepted, "a waiting sender hears Accepted first (%v)", r)
	id := r.result.id
	took := req_reply(worker)
	testing.expectf(t, took.kind == proto.MSG_REQUEST && took.taken.id == id && took.taken.body == "do[31m it\nnow", "the worker takes it without control bytes (%v)", took)
	row := req_row(a, 0, 1)
	testing.expectf(t, row.listening == 0 && row.serving == 1, "the row: %d listening, %d serving", row.listening, row.serving)

	req_answer(worker, a, id, "half way", final = false)
	testing.expect_value(t, req_reply(worker).kind, proto.MSG_OK)
	r = req_reply(sender)
	testing.expectf(t, r.kind == proto.MSG_TELL_PROGRESS && r.result.phase == .Progress && r.result.progress == "half way", "progress reaches the sender (%v)", r)
	req_answer(worker, a, id, "done\x07!")
	testing.expect_value(t, req_reply(worker).kind, proto.MSG_OK)
	r = req_reply(sender)
	testing.expectf(t, r.kind == proto.MSG_TELL_RESULT && r.result.phase == .Finished && r.result.status == .Done && r.result.text == "done!", "the result (%v)", r)

	req_answer(worker, a, id, "again")
	testing.expect_value(t, req_reply(worker).code, proto.Fail_Code.Not_Found) // its sender took the result
	req_result(sender, {id})
	testing.expect_value(t, req_reply(sender).code, proto.Fail_Code.Not_Found)
	testing.expect_value(t, req_row(a, 0, 0).serving, 0)
}

@(test)
test_request_results_wait_for_whoever_reads_them :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "/bin/sleep 100"))
	worker, sender, other: Cli // the worker goes away midway
	if !testing.expect(t, cli_conn(&worker) && cli_conn(&sender) && cli_conn(&other), "connected") do return
	defer cli_close(&sender)
	defer cli_close(&other)

	// no wait: the sender comes back for it
	req_next(&worker, a)
	req_tell(&sender, {to = a, body = "task"})
	r := req_reply(&sender)
	id := r.result.id
	testing.expectf(t, r.kind == proto.MSG_TELL_RESULT && r.result.phase == .Accepted, "accepted (%v)", r)
	took := req_reply(&worker)
	req_result(&sender, {id})
	r = req_reply(&sender)
	testing.expectf(t, r.result.phase == .Running, "still running (%v)", r)
	req_result(&sender, {999_999, id}, wait = true, follow = true)
	testing.expect_value(t, req_reply(&sender).code, proto.Fail_Code.Not_Found) // every id must exist
	req_result(&sender, {id}, wait = true, follow = true)
	// a worker that did not hold it went away: another client answers
	cli_close(&worker)
	req_answer(&other, a, took.taken.id, "step", final = false)
	testing.expect_value(t, req_reply(&other).kind, proto.MSG_OK)
	r = req_reply(&sender)
	testing.expectf(t, r.kind == proto.MSG_TELL_PROGRESS && r.result.progress == "step", "a follower hears progress (%v)", r)
	req_answer(&other, a, took.taken.id, "it failed", failed = true)
	testing.expect_value(t, req_reply(&other).kind, proto.MSG_OK)
	r = req_reply(&sender)
	testing.expectf(t, r.kind == proto.MSG_TELL_RESULT && r.result.status == .Failed && r.result.text == "it failed", "the result (%v)", r)
}
