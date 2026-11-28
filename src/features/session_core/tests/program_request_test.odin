package feature_session_core_tests

// Programs serving queue tasks: flow.serve processes tasks from a session queue
// via p:tasks iterator, finishes tasks with done=ok or fail, and handles cancellation.

import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import proto "../../session_proto"

PROGRAM_SERVER :: `local flow = require "term.flow"
return term.program { name = "server", main = function(p)
  local sess = p:session_open { argv = { "/bin/sh", "-c", "sleep 30" }, name = "served" }
  flow.serve(p, sess, function(p, req)
    if req.text == "fail" then error("cannot do that", 0) end
    if req.text == "self" then p:tell(req, "answered inside", { done = "ok" }); return nil end
    return "did " .. req.text
  end)
end }`

@(private = "file")
_named_session :: proc(name: string) -> (id: u32) {
	for _ in 0 ..< 500 {
		rows: [16]proto.Session_Row
		for r in cli_list_rows(rows[:]) do if r.name == name do return r.id
		time.sleep(10 * time.Millisecond)
	}
	return 0
}

@(test)
test_program_serves_queue_tasks :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	r := prog_make(ti, PROGRAM_SERVER)
	defer prog_free(r)
	th := thread.create_and_start_with_poly_data(r, prog_run)
	sid := _named_session("served")
	sender: Cli
	if !testing.expect(t, sid != 0 && cli_conn(&sender), "served session ready") do return
	defer cli_close(&sender)

	t1, _, ok1 := cli_queue_tell(&sender, {session = sid, action = .Create, text = "build"})
	testing.expect(t, ok1 && t1.seq > 0)
	w1, _, wok1 := cli_queue_wait(&sender, {session = sid, seq = t1.seq, wait_for = .Done, timeout_ms = 5000})
	testing.expect(t, wok1 && w1.task.state == .Done && w1.task.done_result == .Ok)
	testing.expect_value(t, w1.last_msg_text, "did build")

	t2, _, ok2 := cli_queue_tell(&sender, {session = sid, action = .Create, text = "fail"})
	testing.expect(t, ok2 && t2.seq > 0)
	w2, _, wok2 := cli_queue_wait(&sender, {session = sid, seq = t2.seq, wait_for = .Done, timeout_ms = 5000})
	testing.expect(t, wok2 && w2.task.state == .Done && w2.task.done_result == .Fail)

	t3, _, ok3 := cli_queue_tell(&sender, {session = sid, action = .Create, text = "self"})
	testing.expect(t, ok3 && t3.seq > 0)
	w3, _, wok3 := cli_queue_wait(&sender, {session = sid, seq = t3.seq, wait_for = .Done, timeout_ms = 5000})
	testing.expect(t, wok3 && w3.task.state == .Done && w3.task.done_result == .Ok)
	testing.expect_value(t, w3.last_msg_text, "answered inside")

	testing.expect(t, cli_kill(sid), "kill session to stop server")
	thread.join(th)
	thread.destroy(th)
}
