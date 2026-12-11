package feature_session_core_tests

// term.flow against real sessions: expect with what comes in between,
// choose, a timeout with the screen as evidence, a program that ends first,
// a lease a person cancels, and a handoff that ends when the screen says so.

import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import proto "../../../../packages/session_wire"
PROGRAM_FLOWS :: `local flow, input = require "term.flow", require "term.input"
return term.program { name = "flows", main = function(p)
  local sess = p:session_open { argv = { "/bin/sh", "-c",
    "printf 'Continue? [y/n] '; read a; echo answer:$a; echo 'menu: alpha beta'; read b; echo picked:$b; sleep 30" } }
  p:defer(function() p:session_close(sess) end)
  local m = flow.expect(p, sess, "menu:", { on = { { "Continue?", function(p, sess)
    p:send(sess, input.text("y"), input.key("Enter"))
  end } } })
  p:print("menu at row", m.row)
  p:print(flow.choose(p, sess, {
    { "gamma", function() return "gamma?" end },
    { "beta", function(hit) return "beta at col " .. hit.col end },
  }))
  p:print(flow.choose(p, sess, { { "delta", function() end }, default = function() return "none came" end }, { timeout = 0.2 }))
  local ok, e = pcall(flow.expect, p, sess, "never", { timeout = 0.2 })
  p:print(ok, term.error_code(e), tostring(e):find("| menu: alpha beta", 1, true) ~= nil)
  local quick = p:session_open { argv = { "/bin/sh", "-c", "exit 3" } }
  ok, e = pcall(flow.expect, p, quick, "never", { timeout = 5 })
  p:print(ok, term.error_code(e), (tostring(e):match("^[^\n]*")))
end }`

@(test)
test_flow_waits_chooses_and_says_why_it_gave_up :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	r := prog_make(ti, PROGRAM_FLOWS)
	defer prog_free(r)
	prog_run(r)
	want := "menu at row\t3\nbeta at col 13\nnone came\nfalse\ttimeout\ttrue\nfalse\tfailed\tthe program ended (exit 3) before \"never\" showed\n"
	testing.expectf(t, r.code == 0 && r.out == want, "code %d\nstdout %q\nstderr %q", r.code, r.out, r.err)
}

PROGRAM_LEASED :: `local flow = require "term.flow"
return term.program { name = "leased", main = function(p)
  local sess = p:session_open { argv = { "/bin/sh", "-c", "sleep 30" }, name = "lease-me" }
  p:defer(function() p:session_close(sess) end)
  flow.with_lease(p, sess, function() p:print("working"); p:sleep(20) end, { owner = "leased-test" })
end }`

PROGRAM_HANDOFF :: `local flow, input = require "term.flow", require "term.input"
return term.program { name = "handoff", main = function(p)
  local sess = p:session_open { argv = { "/bin/sh" }, name = "hand-me" }
  p:defer(function() p:session_close(sess) end)
  flow.with_lease(p, sess, function()
    p:print("handing over")
    flow.handoff(p, sess, { reason = "type the secret", until_ = "secret-ok" })
    p:print("back")
  end, { owner = "handoff-test" })
end }`

// _person types into the session a program has leased as owner, once it has.
@(private = "file")
_person :: proc(t: ^testing.T, owner: string, keys: ..string) {
	id: u32
	for _ in 0 ..< 300 {
		rows: [8]proto.Session_Row
		for row in cli_list_rows(rows[:]) do if row.controller == owner do id = row.id
		if id != 0 do break
		time.sleep(10 * time.Millisecond)
	}
	if !testing.expectf(t, id != 0, "a program leased a session as %s", owner) do return
	conn: Cli
	if !cli_conn(&conn) do return
	defer cli_close(&conn)
	ch, ok := cli_attach_channel(&conn, id)
	if !ok do return
	time.sleep(200 * time.Millisecond)
	for k in keys {
		cli_type(&conn, ch, k)
		time.sleep(100 * time.Millisecond)
	}
	time.sleep(300 * time.Millisecond)
}

@(test)
test_flow_a_person_ends_a_lease_or_takes_a_handoff :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	leased := prog_make(ti, PROGRAM_LEASED)
	defer prog_free(leased)
	th := thread.create_and_start_with_poly_data(leased, prog_run)
	_person(t, "leased-test", "\x1b")
	thread.join(th)
	thread.destroy(th)
	testing.expectf(t, leased.code == 4 && leased.out == "working\n" && strings.contains(leased.err, "a person pressed Esc or ^C"),
		"Esc refuses: code %d\nstdout %q\nstderr %q", leased.code, leased.out, leased.err)
	handed := prog_make(ti, PROGRAM_HANDOFF)
	defer prog_free(handed)
	th = thread.create_and_start_with_poly_data(handed, prog_run)
	_person(t, "handoff-test", "echo secret", "-ok\r")
	thread.join(th)
	thread.destroy(th)
	testing.expectf(t, handed.code == 0 && handed.out == "handing over\nback\n" && strings.contains(handed.err, "over to you in session"),
		"the handoff ends on the screen: code %d\nstdout %q\nstderr %q", handed.code, handed.out, handed.err)
}
