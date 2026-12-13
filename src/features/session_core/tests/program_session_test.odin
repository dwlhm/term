package feature_session_core_tests

// A term program drives sessions through p (features/program) against a real
// holder and core: it opens one, reads its screen, types under a lease, hears
// a person type, lists and closes it, and fails cleanly when the core goes.

import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import proto "../../../../packages/session_wire"
PROGRAM_DRIVES :: `local input, screen = require "term.input", require "term.screen"
local function until_shows(p, sess, pattern)
  for _ = 1, 100 do
    local s = p:snapshot(sess)
    local hit = screen.find(s, pattern)
    if hit then return hit, s end
    p:wait(sess, { since = s.gen, timeout = 0.2 })
  end
  error("never showed " .. pattern)
end
return term.define { name = "drive", main = function(p)
  local sess = p:session_open { argv = { "/bin/sh", "-c", "printf 'ready\\n'; read x; echo \"got:$x\"; sleep 30" }, name = "driven", cols = 60, rows = 10 }
  local hit = until_shows(p, sess, "^ready$")
  p:print("ready at", hit.row, hit.col)
  p:lease(sess)
  p:send(sess, input.text("hello"), input.key("Enter"))
  local got, s = until_shows(p, sess, "^got:(%a+)$")
  p:print("echoed", got[1], s.cols, s.rows)
  p:release(sess)
  local row = p:session("driven")
  p:print("listed", row.id == sess.id, row.name)
  local ok, e = pcall(p.send, p, sess, input.key("NoSuchKey"))
  p:print("bad key:", ok, (tostring(e):gsub("^.-: ", "")))
  p:session_close(sess)
  local ok2 = pcall(p.snapshot, p, sess)
  p:print("closed:", not ok2 or "still there")
end }`

@(test)
test_a_program_drives_a_session :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	r := prog_make(ti, PROGRAM_DRIVES)
	defer prog_free(r)
	prog_run(r)
	want := "ready at\t1\t1\necho"
	testing.expectf(t, r.code == 0 && strings.has_prefix(r.out, want) && strings.contains(r.out, "echoed\thello\t60\t10\n") &&
		strings.contains(r.out, "listed\ttrue\tdriven\n") && strings.contains(r.out, "bad key:\tfalse\tinput 1: unknown key \"NoSuchKey\"") &&
		strings.contains(r.out, "closed:\ttrue\n"), "code %d\nstdout %q\nstderr %q", r.code, r.out, r.err)
}

PROGRAM_HEARS :: `local input, screen = require "term.input", require "term.screen"
return term.define { name = "hear", main = function(p)
  local sess = p:session_open { argv = { "/bin/sh", "-c", "sleep 30" }, name = "heard" }
  p:lease(sess, "hear-test")
  local events = p:lease_events(sess)
  p:print("leased")
  local ev = events:next()
  p:print(ev.kind, ev.bytes, ev.interrupt)
  ev = events:next()
  p:print(ev.kind, ev.interrupt)
  p:session_close(sess)
end }`

@(test)
test_a_program_hears_a_person_type_under_its_lease :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	r := prog_make(ti, PROGRAM_HEARS)
	defer prog_free(r)
	th := thread.create_and_start_with_poly_data(r, prog_run)
	// a person types in the leased session from another link
	id: u32
	for _ in 0 ..< 200 {
		rows: [8]proto.Session_Row
		if rs := cli_list_rows(rows[:]); len(rs) > 0 && rs[0].controller == "hear-test" do id = rs[0].id
		if id != 0 do break
		time.sleep(10 * time.Millisecond)
	}
	if testing.expect(t, id != 0, "the program leased its session") {
		conn: Cli
		if cli_conn(&conn) {
			ch, ok := cli_attach_channel(&conn, id)
			if ok {
				cli_type(&conn, ch, "x")
				time.sleep(100 * time.Millisecond)
				cli_type(&conn, ch, "\x03")
				time.sleep(200 * time.Millisecond)
			}
			cli_close(&conn)
		}
	}
	thread.join(th)
	thread.destroy(th)
	testing.expectf(t, r.code == 0 && r.out == "leased\nhuman\tx\tfalse\nhuman\ttrue\n", "code %d\nstdout %q\nstderr %q", r.code, r.out, r.err)
}

PROGRAM_LOSES_CORE :: `return term.define { name = "lose", main = function(p)
  local sess = p:session_open { argv = { "/bin/sh", "-c", "sleep 30" } }
  p:print("opened")
  p:wait(sess, { since = 1 << 40, timeout = 20 })
end }`

@(test)
test_a_program_fails_cleanly_when_the_core_goes :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	r := prog_make(ti, PROGRAM_LOSES_CORE)
	defer prog_free(r)
	th := thread.create_and_start_with_poly_data(r, prog_run)
	time.sleep(500 * time.Millisecond)
	start := time.tick_now()
	tiers_core_restart_stop(ti)
	thread.join(th)
	thread.destroy(th)
	testing.expectf(t, r.code == 1 && r.out == "opened\n" && strings.contains(r.err, "the session core went away") && time.tick_since(start) < 5 * time.Second,
		"code %d\nstdout %q\nstderr %q", r.code, r.out, r.err)
	tiers_core_start(ti) // tiers_stop expects a core to shut down
}

PROGRAM_SELF_CONFINE :: `return term.define {
  name = "observer_only",
  allow = {
    observe = { sessions = "any", expiry = "1h" },
  },
  main = function(p)
    local list = p:sessions()
    assert(type(list) == "table", "observe must succeed")
    local ok, err = pcall(function()
      p:session_open { argv = { "/bin/sh", "-c", "sleep 1" } }
    end)
    assert(not ok, "spawn outside allow must be refused by core")
    assert(term.error_code(err) == "refused", "expected refused code, got " .. tostring(term.error_code(err)) .. ": " .. tostring(err))
    p:print("confined_ok")
  end,
}`

@(test)
test_self_confining_define_narrows_core_link :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	r := prog_make(ti, PROGRAM_SELF_CONFINE)
	defer prog_free(r)
	prog_run(r)
	testing.expectf(t, r.code == 0 && r.out == "confined_ok\n", "code %d\nstdout %q\nstderr %q", r.code, r.out, r.err)
}
