package feature_program_tests

// The kernel: fibers, queues, defers and how a program ends.

import "core:c"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"

@(private = "file")
_expect :: proc(t: ^testing.T, r: Run, code: int, out := "", err_has := "", loc := #caller_location) -> bool {
	ok := r.code == code && r.out == out && strings.contains(r.err, err_has)
	return testing.expectf(t, ok, "want code %d, stdout %q, stderr with %q; got %s", code, out, err_has, rig_describe(r), loc = loc)
}

@(test)
test_fibers_queue_join_and_defers :: proc(t: ^testing.T) {
	r := rig_run(`return term.define { name = "t", main = function(p)
  local q = p:queue()
  local maker = p:spawn(function(n)
    for i = 1, n do p:sleep(0.001); q:push(i) end
    q:close()
    return "made", n
  end, 3)
  p:defer(function() p:print("first defer, last to run") end)
  p:defer(function() p:sleep(0.001); p:print("defers may wait") end)
  for i in q:iter() do p:print(i) end
  p:print(maker:join())
end }`)
	_expect(t, r, 0, "1\n2\n3\nmade\t3\ndefers may wait\nfirst defer, last to run\n")
}

@(test)
test_a_childs_error_goes_to_its_joiner_else_its_parent :: proc(t: ^testing.T) {
	joined := rig_run(`return term.define { name = "t", main = function(p)
  local c = p:spawn(function() p:sleep(0.001); error("boom", 0) end)
  local ok, e = pcall(c.join, c)
  p:print(ok, e)
end }`)
	_expect(t, joined, 0, "false\tboom\n")
	unjoined := rig_run(`return term.define { name = "t", main = function(p)
  p:defer(function() p:print("parent's defer") end)
  p:spawn(function() error("lost child", 0) end)
  p:sleep(10)
  p:print("not reached")
end }`)
	_expect(t, unjoined, 1, "parent's defer\n", "t: lost child")
}

@(test)
test_cancel_runs_defers_and_children_never_outlive :: proc(t: ^testing.T) {
	start := time.tick_now()
	r := rig_run(`return term.define { name = "t", main = function(p)
  local c = p:spawn(function()
    p:defer(function() p:print("child cleaned up") end)
    p:sleep(60)
  end)
  local d = p:spawn(function() p:sleep(60) end)
  p:sleep(0.001)
  d:cancel()
  local ok, e = pcall(d.join, d)
  p:print("cancelled:", ok, tostring(e))
  -- main returns: c is cancelled, not waited for 60 s
end }`)
	_expect(t, r, 0, "cancelled:\tfalse\tcancelled\nchild cleaned up\n")
	testing.expect(t, time.tick_since(start) < 5 * time.Second, "a child does not outlive main")
}

@(test)
test_how_main_ends_is_the_exit_code :: proc(t: ^testing.T) {
	_expect(t, rig_run(`return term.define { name = "t", main = function(p) return 7 end }`), 7)
	_expect(t, rig_run(`return term.define { name = "t", main = function(p) return false end }`), 1)
	_expect(t, rig_run(`return term.define { name = "t", main = function(p) return "x" end }`), 1, "", "main returned x")
	_expect(t, rig_run(`return term.define { name = "t", main = function(p) error("bad") end }`), 1, "", "main.lua:1: bad")
	_expect(t, rig_run(`return term.define { name = "t", main = function(p) local q = p:queue(); q:pop() end }`), 1, "", "every fiber waits")
}

@(test)
test_an_endless_loop_and_a_memory_hog_are_stopped :: proc(t: ^testing.T) {
	start := time.tick_now()
	_expect(t, rig_run(`return term.define { name = "t", main = function(p) while true do end end }`), 1, "", "CPU budget")
	testing.expect(t, time.tick_since(start) < 5 * time.Second, "the budget ends it")
	_expect(t, rig_run(`return term.define { name = "t", main = function(p)
  local t = {}
  for i = 1, 1e9 do t[i] = string.rep("x", 1024) .. i end
end }`), 1, "", "not enough memory")
}

@(test)
test_own_coroutines_may_wait_but_not_yield_a_fiber :: proc(t: ^testing.T) {
	r := rig_run(`return term.define { name = "t", main = function(p)
  local gen = coroutine.wrap(function()
    for i = 1, 2 do p:sleep(0.001); coroutine.yield(i * 10) end
  end)
  p:print(gen(), gen())
  local ok, e = pcall(coroutine.yield, 1)
  p:print(ok, (e:gsub("^.-: ", "")))
end }`)
	_expect(t, r, 0, "10\t20\nfalse\tcoroutine.yield outside a coroutine of your own (wait with p's methods)\n")
}

@(test)
test_input_comes_or_times_out :: proc(t: ^testing.T) {
	r := rig_run(`return term.define { name = "t", main = function(p)
  p:print(p:input())
  p:print(p:input { timeout = 0.01 })
end }`, input = "typed")
	_expect(t, r, 0, "typed\nnil\n")
	none := rig_run(`return term.define { name = "t", main = function(p) p:print(p:input { timeout = 0.01 }) end }`)
	_expect(t, none, 0, "nil\n")
	// Untimed p:input() on an invalid stdin Stream{} must complete with EOF (nil), not hang.
	eof_none := rig_run(`return term.define { name = "t", main = function(p) p:print(p:input()) end }`)
	_expect(t, eof_none, 0, "nil\n")
}

@(test)
test_p_checks_what_it_is_given :: proc(t: ^testing.T) {
	_expect(t, rig_run(`return term.define { name = "t", main = function(p) p:sleep(-1) end }`), 1, "", "sleep takes seconds")
	_expect(t, rig_run(`return term.define { name = "t", main = function(p) p:read_file("nope.txt") end }`), 1, "", "nope.txt")
	_expect(t, rig_run(`return term.define { name = "t", main = function(p) p:raw(true) end }`), 1, "", "not a terminal")
	_expect(t, rig_run(`return term.define { name = "t", main = function(p) local q = p:queue(); q:push(nil) end }`), 1, "", "cannot hold nil")
}

// _signal_run runs source in a child process, sends it SIGINT `times` times
// (after 300 ms, then 100 ms apart) and gives its exit code and stdout.
@(private = "file")
_signal_run :: proc(source: string, times: int) -> (code: int, out: string) {
	dir := rig_dir()
	path := rig_write(dir, "main.lua", source)
	pid := posix.fork()
	if pid == 0 {
		r := rig_run_path(path, nil, nil, dir)
		posix._exit(c.int(r.code))
	}
	time.sleep(300 * time.Millisecond)
	for _ in 0 ..< times {
		posix.kill(pid, .SIGINT)
		time.sleep(100 * time.Millisecond)
	}
	status: c.int
	for _ in 0 ..< 200 {
		if posix.waitpid(pid, &status, {.NOHANG}) == pid do break
		time.sleep(50 * time.Millisecond)
	}
	data, _ := os.read_entire_file(strings.concatenate({dir, "/stdout"}, context.temp_allocator), context.temp_allocator)
	return int(posix.WEXITSTATUS(status)) if posix.WIFEXITED(status) else -1, string(data)
}

@(test)
test_interrupt_cancels_then_stops :: proc(t: ^testing.T) {
	code, out := _signal_run(`return term.define { name = "t", main = function(p)
  p:defer(function() p:print("cleaned up") end)
  p:sleep(60)
end }`, 1)
	testing.expectf(t, code == 5 && out == "cleaned up\n", "^C cancels: code %d, stdout %q", code, out)
	// it swallows every cancel and never waits: the second ^C ends it anyway
	code, out = _signal_run(`return term.define { name = "t", main = function(p)
  p:print("started")
  while true do pcall(p.sleep, p, 60) end
end }`, 2)
	testing.expectf(t, code == 5 && out == "started\n", "a second ^C stops: code %d, stdout %q", code, out)
	// one ^C, and it waits on in a defer: the grace ends it
	start := time.tick_now()
	code, out = _signal_run(`return term.define { name = "t", main = function(p)
  p:defer(function() p:print("stuck"); p:sleep(60) end)
  p:sleep(60)
end }`, 1)
	took := time.tick_since(start)
	testing.expectf(t, code == 5 && out == "stuck\n" && took > 4 * time.Second && took < 8 * time.Second, "the grace stops: code %d, stdout %q after %v", code, out, took)
}
