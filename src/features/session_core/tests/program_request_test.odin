package feature_session_core_tests

// Requests from programs: flow.serve answers what others tell a session it
// opened (progress, a failure, a cancel that stops its handler); p:tell is
// refused with no worker, follows a worker's progress, and a NEXT a fiber
// gave up on takes nothing; a request the program holds ends with it.

import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import proto "../../session_proto"

PROGRAM_SERVER :: `local flow = require "term.flow"
return term.program { name = "server", main = function(p)
  local sess = p:session_open { argv = { "/bin/sh", "-c", "sleep 30" }, name = "served" }
  flow.serve(p, sess, function(p, req)
    if req.body == "fail" then error("cannot do that", 0) end
    if req.body == "self" then p:answer(req, "answered inside"); return nil end
    if req.body == "slow" then p:defer(function() p:log("handler stopped") end); p:sleep(20) end
    p:progress(req, "working on " .. req.body)
    return "did " .. req.body
  end)
end }`

// _named waits for the session called name to list n workers waiting.
@(private = "file")
_named :: proc(name: string, listening: u32) -> (id: u32) {
	for _ in 0 ..< 500 {
		rows: [16]proto.Session_Row
		for r in cli_list_rows(rows[:]) do if r.name == name && r.listening == listening do return r.id
		time.sleep(10 * time.Millisecond)
	}
	return 0
}

@(test)
test_program_serves_requests :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	r := prog_make(ti, PROGRAM_SERVER)
	defer prog_free(r)
	th := thread.create_and_start_with_poly_data(r, prog_run)
	sid := _named("served", 1)
	sender: Cli
	if !testing.expect(t, sid != 0 && cli_conn(&sender), "the program serves a session") do return
	req_tell(&sender, {to = sid, body = "build", wait = true})
	_ = req_reply(&sender) // Accepted
	note, res := req_reply(&sender), req_reply(&sender)
	testing.expectf(t, note.result.progress == "working on build" && res.result.status == .Done && res.result.text == "did build", "served: %v / %v", note, res)
	_named("served", 1)
	req_tell(&sender, {to = sid, body = "fail", wait = true})
	_ = req_reply(&sender)
	res = req_reply(&sender)
	testing.expectf(t, res.result.status == .Failed && res.result.text == "cannot do that", "an error answers failed: %v", res)
	_named("served", 1)
	req_tell(&sender, {to = sid, body = "self", wait = true})
	_ = req_reply(&sender)
	res = req_reply(&sender)
	testing.expectf(t, res.result.status == .Done && res.result.text == "answered inside", "nil: answered another way, not twice: %v", res)
	_named("served", 1)
	req_tell(&sender, {to = sid, body = "slow"})
	slow := req_reply(&sender).result.id
	time.sleep(200 * time.Millisecond)
	req_cancel(&sender, slow)
	testing.expect_value(t, req_reply(&sender).kind, proto.MSG_OK)
	testing.expect(t, _named("served", 1) == sid, "it listens again after a cancel")
	cli_close(&sender)
	testing.expect(t, cli_kill(sid), "the session goes: serve ends")
	thread.join(th)
	thread.destroy(th)
	testing.expectf(t, r.code == 1 && strings.contains(r.err, "handler stopped"), "a cancel stops the handler; code %d\nstderr %q", r.code, r.err)
}

PROGRAM_ASKER :: `local flow = require "term.flow"
return term.program { name = "asker", main = function(p)
  local mine = p:session_open { argv = { "/bin/sh", "-c", "sleep 30" }, name = "asked" }
  local work = p:session_open { argv = { "/bin/sh", "-c", "sleep 30" }, name = "work" }
  local ok, e = pcall(p.tell, p, mine, "hi")
  p:print(ok, term.error_code(e))
  p:print(p:next_request(mine, { timeout = 0.2 }))
  pcall(flow.within, p, 0.2, function() p:next_request(mine) end)
  ok, e = pcall(p.tell, p, mine, "after")
  p:print(ok, term.error_code(e))
  while p:session("work").listening == 0 do p:sleep(0.02) end
  local notes = {}
  p:print(p:tell(work, "task", { progress = function(n) notes[#notes + 1] = n end }), table.concat(notes, ","))
  while p:session("work").listening == 0 do p:sleep(0.02) end
  ok, e = pcall(flow.within, p, 0.3, p.tell, p, work, "abandoned")
  p:print(ok, term.error_code(e))
  local req = p:next_request(mine)
  p:print("took", req.body, req.from)
end }`

@(test)
test_program_tells_and_holds :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	r := prog_make(ti, PROGRAM_ASKER)
	defer prog_free(r)
	th := thread.create_and_start_with_poly_data(r, prog_run)
	worker, sender: Cli
	if !testing.expect(t, cli_conn(&worker) && cli_conn(&sender), "connected") do return
	defer cli_close(&worker)
	defer cli_close(&sender)
	work := _named("work", 0)
	req_next(&worker, work)
	took := req_reply(&worker)
	req_answer(&worker, work, took.taken.id, "step 1", final = false)
	_ = req_reply(&worker)
	req_answer(&worker, work, took.taken.id, "task done")
	_ = req_reply(&worker)
	req_next(&worker, work)
	abandoned := req_reply(&worker)
	ended := req_reply(&worker)
	testing.expectf(t, abandoned.taken.body == "abandoned" && ended.kind == proto.MSG_REQUEST_ENDED && ended.ended.id == abandoned.taken.id && ended.ended.status == .Cancelled,
		"a tell its fiber gave up on is cancelled: %v / %v", abandoned, ended)
	asked := _named("asked", 1)
	req_tell(&sender, {to = asked, body = "held", wait = true})
	_ = req_reply(&sender)
	res := req_reply(&sender)
	thread.join(th)
	thread.destroy(th)
	want := "false\trefused\nnil\nfalse\trefused\ntask done\tstep 1\nfalse\ttimeout\ntook\theld\t0\n"
	testing.expectf(t, r.code == 0 && r.out == want, "code %d\nstdout %q\nstderr %q", r.code, r.out, r.err)
	testing.expectf(t, res.result.status == .Error && res.result.text == "the worker went away", "a held request ends with the program: %v", res)
	testing.expect(t, cli_kill(asked) && cli_kill(work), "sessions removed")
}
