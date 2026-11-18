package feature_session_core_tests

// A term program drives sessions through p (features/program) against a real
// holder and core: it opens one, reads its screen, types under a lease, hears
// a person type, lists and closes it, and fails cleanly when the core goes.

import "base:runtime"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import program "../../program"
import proto "../../session_proto"

@(private = "file")
_Run :: struct {
	path, dir: string,
	code:      int,
	out, err:  string,
	alloc:     runtime.Allocator, // the test's: a run in another thread still frees right
}

// _program_run runs source with stdout and stderr in files of its own dir.
@(private = "file")
_program_run :: proc(r: ^_Run) {
	open :: proc(path: string) -> posix.FD {
		return posix.open(strings.clone_to_cstring(path, context.temp_allocator), {.WRONLY, .CREAT, .TRUNC}, {.IRUSR, .IWUSR})
	}
	out, err := strings.concatenate({r.dir, "/out"}, context.temp_allocator), strings.concatenate({r.dir, "/err"}, context.temp_allocator)
	opts := program.Run_Opts{stdin = -1, stdout = open(out), stderr = open(err), cwd = r.dir, home = r.dir, shell = "/bin/sh"}
	r.code = program.program_run(r.path, nil, opts)
	posix.close(opts.stdout)
	posix.close(opts.stderr)
	o, _ := os.read_entire_file(out, r.alloc)
	e, _ := os.read_entire_file(err, r.alloc)
	r.out, r.err = string(o), string(e)
}

@(private = "file")
_program :: proc(t: ^Tiers, source: string) -> ^_Run {
	r := new(_Run)
	r.alloc = context.allocator
	tmpl := strings.clone_to_cstring("/tmp/tsp-XXXXXX", context.temp_allocator) // not the session dir: the core removes that
	r.dir = strings.clone_from_cstring(cstring(posix.mkdtemp(([^]u8)(tmpl))))
	r.path = strings.concatenate({r.dir, "/main.lua"})
	_ = os.write_entire_file(r.path, transmute([]u8)source)
	return r
}

@(private = "file")
_free :: proc(r: ^_Run) {
	_ = os.remove_all(r.dir)
	delete(r.path); delete(r.dir); delete(r.out); delete(r.err)
	free(r)
}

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
return term.program { name = "drive", main = function(p)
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
	r := _program(ti, PROGRAM_DRIVES)
	defer _free(r)
	_program_run(r)
	want := "ready at\t1\t1\necho"
	testing.expectf(t, r.code == 0 && strings.has_prefix(r.out, want) && strings.contains(r.out, "echoed\thello\t60\t10\n") &&
		strings.contains(r.out, "listed\ttrue\tdriven\n") && strings.contains(r.out, "bad key:\tfalse\tinput 1: unknown key \"NoSuchKey\"") &&
		strings.contains(r.out, "closed:\ttrue\n"), "code %d\nstdout %q\nstderr %q", r.code, r.out, r.err)
}

PROGRAM_HEARS :: `local input, screen = require "term.input", require "term.screen"
return term.program { name = "hear", main = function(p)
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
	r := _program(ti, PROGRAM_HEARS)
	defer _free(r)
	th := thread.create_and_start_with_poly_data(r, _program_run)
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

PROGRAM_LOSES_CORE :: `return term.program { name = "lose", main = function(p)
  local sess = p:session_open { argv = { "/bin/sh", "-c", "sleep 30" } }
  p:print("opened")
  p:wait(sess, { since = 1 << 40, timeout = 20 })
end }`

@(test)
test_a_program_fails_cleanly_when_the_core_goes :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	r := _program(ti, PROGRAM_LOSES_CORE)
	defer _free(r)
	th := thread.create_and_start_with_poly_data(r, _program_run)
	time.sleep(500 * time.Millisecond)
	start := time.tick_now()
	tiers_core_restart_stop(ti)
	thread.join(th)
	thread.destroy(th)
	testing.expectf(t, r.code == 1 && r.out == "opened\n" && strings.contains(r.err, "the session core went away") && time.tick_since(start) < 5 * time.Second,
		"code %d\nstdout %q\nstderr %q", r.code, r.out, r.err)
	tiers_core_start(ti) // tiers_stop expects a core to shut down
}
