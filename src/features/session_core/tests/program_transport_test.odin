package feature_session_core_tests

// Adapters a program runs (p:adapter, the native side of term.transport),
// against scripts/transport/fake_adapter.py: an OPEN given twice stops the
// adapter; past 32 waiting OPENs the next is refused at once; an exit code
// ends the stream with it; closing the stream ends the adapter's whole
// group; an admitted party speaks the session link on the fd it gets.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"

// _fake runs body (Lua, with ad = the adapter in MODE writing to OUT) as a
// program; what it printed.
@(private = "file")
_fake :: proc(t: ^testing.T, ti: ^Tiers, mode, body: string) -> (out: string, file: string) {
	cwd, _ := os.get_working_directory(context.temp_allocator)
	r := prog_make(ti, "")
	defer prog_free(r)
	file = strings.concatenate({r.dir, "/fake.out"}, context.temp_allocator)
	src := fmt.tprintf(`return term.program {{ name = "fake", main = function(p)
  local ad = p:adapter({{ "python3", "-I", %q, %q, %q }})
%s
end }}`, strings.concatenate({cwd, "/scripts/transport/fake_adapter.py"}, context.temp_allocator), mode, file, body)
	_ = os.write_entire_file(r.path, transmute([]u8)src)
	prog_run(r)
	testing.expectf(t, r.code == 0, "%s: exit %d, %s", mode, r.code, r.err)
	got, _ := os.read_entire_file(file, context.temp_allocator)
	return strings.clone(r.out, context.temp_allocator), string(got)
}

PROGRAM_FAKE_ITER :: `  local n = 0
  local ok, err = pcall(function() for o in ad:iter() do n = n + 1; ON_OPEN end end)
  p:print(n, ok, tostring(err))`

@(private = "file")
_iter :: proc(on_open: string) -> string {
	s, _ := strings.replace_all(PROGRAM_FAKE_ITER, "ON_OPEN", on_open, context.temp_allocator)
	return s
}

@(test)
test_adapter_breaking_or_failing_ends_its_stream :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "echo SESSION_A; /bin/cat"))
	out, _ := _fake(t, ti, "dup", _iter(""))
	testing.expectf(t, strings.contains(out, "false") && strings.contains(out, "OPEN 1 while 1 still waits"), "a second OPEN 1 stops it: %q", out)
	out, _ = _fake(t, ti, "exit3", _iter(""))
	testing.expectf(t, strings.has_prefix(out, "0\tfalse") && strings.contains(out, "exited with 3"), "its exit code ends the stream: %q", out)
	out, _ = _fake(t, ti, "flood", _iter(`p:refuse(ad, o.id, "no")`))
	testing.expectf(t, out == "32\ttrue\tnil\n", "32 wait, the 33rd is refused at once, then it exits 0: %q", out)
	testing.expect(t, wait_cli_screen(a, "SESSION_A"), "a session beside them lives on")
}

@(test)
test_adapter_closed_ends_its_group :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	v := view_open()
	defer view_close(v)
	_ = view_attached(v, view_sh(v, "/bin/sleep 100"))
	out, file := _fake(t, ti, "group", `  ad:next(); ad:close(); p:print("closed")`)
	testing.expect_value(t, out, "closed\n")
	n, _ := strconv.parse_int(file)
	pid := posix.pid_t(n)
	gone := false
	for _ in 0 ..< 200 {
		gone = pid > 0 && posix.kill(pid, posix.Signal(0)) != .OK
		if gone do break
		time.sleep(10 * time.Millisecond)
	}
	testing.expectf(t, gone, "what the adapter started (pid %d) went with it", pid)
}

@(test)
test_admitted_party_speaks_the_session_link :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 60 * time.Second)
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	v := view_open()
	defer view_close(v)
	_ = view_attached(v, view_sh(v, "echo READY; /bin/sleep 100"))
	out, file := _fake(t, ti, "admit", _iter(`p:admit(ad, o.id, { principal = "test:x", grant = { control = false } })`))
	testing.expectf(t, out == "1\ttrue\tnil\n", "admitted, then the adapter exits 0: %q", out)
	testing.expectf(t, file == "80 1", "LIST on the fd it got sees the one session: %q", file)
}
