package feature_program

// The native loop under the kernel: resume Lua until every fiber waits, then
// wait for what can wake one (a timer, input, ^C), and resume it with those
// events. The first ^C or SIGTERM cancels the program (its defers run); a
// second one, or PROGRAM_GRACE without an end, stops it outright.

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:strings"
import "core:sys/posix"
import "core:time"
import ipc "../../../packages/ipc"
import pty "../../../packages/pty"
import wait "../../../packages/wait"
import lua "../../platform/lua"

PROGRAM_GRACE :: 5 * time.Second
EXIT_STOPPED :: 5 // cancelled (the exit code a cancelled program ends with too)

@(private = "file")
_sig_wake: uintptr // atomic wait.Wake_Token._raw
@(private = "file")
_sig_count: i32 // ^C and SIGTERM so far (the handler adds; atomic)
@(private = "file")
_grace: time.Tick // the first one's deadline to end
@(private = "file")
_cancelled: bool // the kernel was told (it cancels the program)

@(private = "file")
Signals :: struct {
	int_old, term_old, pipe_old: posix.sigaction_t,
	installed:                   bool,
}

@(private = "file")
_on_signal :: proc "c" (sig: posix.Signal) {
	saved := posix.errno()
	intrinsics.atomic_add(&_sig_count, 1)
	wait.wake_signal({_raw = intrinsics.atomic_load(&_sig_wake)})
	posix.errno(saved)
}

@(private = "file")
_signals_install :: proc(s: ^Signals, set: ^wait.Poll_Set) -> bool {
	_sig_count, _grace, _cancelled = 0, {}, false
	intrinsics.atomic_store(&_sig_wake, wait.wake_token(set)._raw)
	act := posix.sigaction_t{sa_handler = _on_signal}
	posix.sigemptyset(&act.sa_mask)
	ign := posix.sigaction_t{sa_handler = auto_cast posix.SIG_IGN}
	posix.sigemptyset(&ign.sa_mask)
	posix.sigaction(.SIGINT, &act, &s.int_old)
	posix.sigaction(.SIGTERM, &act, &s.term_old)
	posix.sigaction(.SIGPIPE, &ign, &s.pipe_old) // a closed output is a write error, not death
	s.installed = true
	return true
}

@(private = "file")
_signals_restore :: proc(s: ^Signals) {
	if !s.installed do return
	mask, old_mask: posix.sigset_t
	posix.sigemptyset(&mask)
	posix.sigaddset(&mask, .SIGINT)
	posix.sigaddset(&mask, .SIGTERM)
	posix.pthread_sigmask(.BLOCK, &mask, &old_mask)
	intrinsics.atomic_store(&_sig_wake, 0)
	posix.sigaction(.SIGINT, &s.int_old, nil)
	posix.sigaction(.SIGTERM, &s.term_old, nil)
	posix.sigaction(.SIGPIPE, &s.pipe_old, nil)
	s.installed = false
	posix.pthread_sigmask(.SETMASK, &old_mask, nil)
	_sig_count, _grace = 0, {} // a later program starts afresh
}

// program_loop resumes T (the kernel's root: M.run and its 3 arguments)
// until it returns (exit code, stdout text, stderr text).
program_loop :: proc(pg: ^Program, T: ^lua.State) -> int {
	set: wait.Poll_Set
	if wait.init(&set, 4) != .None do return _fail(pg, "cannot create poll set")
	defer wait.destroy(&set)
	sig: Signals
	if !_signals_install(&sig, &set) do return _fail(pg, "cannot install signal handlers")
	defer _signals_restore(&sig) // LIFO: restores signals before wait.destroy(&set)
	nargs := c.int(3)
	for {
		nres: c.int
		vm_slice_begin(pg.vm)
		status := lua.resume(T, nil, nargs, &nres)
		vm_slice_end(pg.vm)
		if status == lua.OK do return _finish(pg, T, nres)
		if status != lua.YIELD do return _fail(pg, lua.tostring(T, -1))
		lua.pop(T, nres)
		events := _wait(pg, &set)
		if events.stop do return _fail(pg, STOPPED, EXIT_STOPPED)
		ops_push_done(pg, T)
		n := lua.Integer(lua.rawlen(T, -1))
		if events.signal do _push_flag(T, "signal", &n)
		if events.deadlock do _push_flag(T, "deadlock", &n)
		nargs = 1
	}
}

@(private = "file")
Events :: struct {
	signal, deadlock, stop: bool,
}

@(private = "file")
_Wait_Flag :: struct {
	watch: wait.Watch,
	ready: bool,
}

@(private = "file")
_on_watch_ready :: proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
	f := (^_Wait_Flag)(user)
	f.ready = true
	if ev == .Ended do f.watch = 0
}

// _wait blocks until an op ends, a signal comes, or nothing can wake Lua.
@(private = "file")
_wait :: proc(pg: ^Program, set: ^wait.Poll_Set) -> (ev: Events) {
	if len(pg.done) > 0 do return
	if len(pg.ops) == 0 && intrinsics.atomic_load(&_sig_count) == 0 {
		ev.deadlock = true
		return
	}
	core_f, in_f: _Wait_Flag
	defer {
		wait.unwatch(set, core_f.watch)
		wait.unwatch(set, in_f.watch)
	}
	for len(pg.done) == 0 && !ev.signal {
		core_due: i64
		if pg.core_open {
			if src, want, due_ns, ok := ipc.client_wait_source(&pg.core); ok {
				core_due = due_ns
				if core_f.watch == 0 {
					if w, err := wait.watch(set, src, _on_watch_ready, &core_f, want); err == .None do core_f.watch = w
				} else {
					wait.set_want(set, core_f.watch, want)
				}
			} else if core_f.watch != 0 {
				wait.unwatch(set, core_f.watch)
				core_f.watch = 0
			}
		} else if core_f.watch != 0 {
			wait.unwatch(set, core_f.watch)
			core_f.watch = 0
		}

		if _has_input(pg) && !wait.stream_valid(pg.opts.stdin) {
			ops_read_input(pg)
			if len(pg.done) > 0 do break
		}
		want_input := _has_input(pg) && wait.stream_valid(pg.opts.stdin)
		if want_input {
			if in_f.watch == 0 {
				if w, err := wait.watch(set, wait.stream_wait_source(pg.opts.stdin), _on_watch_ready, &in_f, {.Readable}); err == .None {
					in_f.watch = w
				}
			}
		} else if in_f.watch != 0 {
			wait.unwatch(set, in_f.watch)
			in_f.watch = 0
		}

		core_f.ready, in_f.ready = false, false
		wait.wait(set, _due_ns(pg, _grace, core_due))
		_ = wait.woken(set)

		if intrinsics.atomic_load(&_sig_count) > 0 && !_cancelled {
			_cancelled, ev.signal = true, true
		}
		if _stop_due() {
			ev.stop = true
			return
		}
		core_pump(pg) // also its keepalive, when due
		if !pg.core_open && core_f.watch != 0 {
			wait.unwatch(set, core_f.watch)
			core_f.watch = 0
		}
		if in_f.ready do ops_read_input(pg)
		_end_due(pg)
		if len(pg.ops) == 0 && len(pg.done) == 0 && !ev.signal do break
	}
	return
}

// _stop_due starts the grace at the first signal; true once a second came or
// the grace is over.
@(private = "file")
_stop_due :: proc "contextless" () -> bool {
	n := intrinsics.atomic_load(&_sig_count)
	if n == 0 do return false
	if _grace == {} do _grace = time.tick_add(time.tick_now(), PROGRAM_GRACE)
	return n >= 2 || time.tick_diff(_grace, time.tick_now()) >= 0
}

STOPPED :: "stopped (it did not end after it was cancelled)"

// program_check_stop: the VM's hook asks while Lua runs, so a program that
// never waits (or swallows its cancel) still stops: its terminal is put back
// and the process ends at once.
program_check_stop :: proc "contextless" (L: ^lua.State) {
	if !_stop_due() do return
	context = runtime.default_context()
	pg := program_of(L)
	if pg == nil do posix._exit(EXIT_STOPPED)
	if pg.raw do pty.tty_raw_exit(pg.tty_dev, &pg.tty)
	_ = _fail(pg, STOPPED)
	posix._exit(EXIT_STOPPED)
}

@(private = "file")
_has_input :: proc(pg: ^Program) -> bool {
	for op in pg.ops do if op.kind == .Input do return true
	return false
}

// _due_ns: the nearest deadline (an op's, the grace or the core link's
// keepalive), -1: none.
@(private = "file")
_due_ns :: proc(pg: ^Program, grace: time.Tick, core_due: i64) -> i64 {
	next: i64 = -1
	_min_due :: proc(cur: ^i64, cand: i64) {
		if cand <= 0 do return
		if cur^ < 0 || cand < cur^ do cur^ = cand
	}
	_min_due(&next, grace._nsec)
	_min_due(&next, core_due)
	for op in pg.ops do _min_due(&next, op.deadline._nsec)
	return next
}

// _end_due ends the ops whose deadline has passed (an input: nil, timed out).
@(private = "file")
_end_due :: proc(pg: ^Program) {
	now := time.tick_now()
	for i := len(pg.ops) - 1; i >= 0; i -= 1 {
		op := pg.ops[i]
		if op.deadline != {} && time.tick_diff(op.deadline, now) >= 0 do ops_finish(pg, i)
	}
}

@(private = "file")
_push_flag :: proc(T: ^lua.State, name: cstring, n: ^lua.Integer) {
	lua.createtable(T, 0, 1)
	lua.pushboolean(T, 1)
	lua.setfield(T, -2, name)
	n^ += 1
	lua.rawseti(T, -2, n^)
}

// _finish prints what M.run returned and gives its exit code.
@(private = "file")
_finish :: proc(pg: ^Program, T: ^lua.State, nres: c.int) -> int {
	base := lua.gettop(T) - nres
	code := int(lua.tointegerx(T, base + 1, nil)) if nres >= 1 else 1
	if nres >= 2 && lua.type(T, base + 2) == .String do _ = write_all(pg.opts.stdout, transmute([]u8)strings.concatenate({lua.tostring(T, base + 2), "\n"}, context.temp_allocator))
	if nres >= 3 && lua.type(T, base + 3) == .String do _ = write_all(pg.opts.stderr, transmute([]u8)strings.concatenate({lua.tostring(T, base + 3), "\n"}, context.temp_allocator))
	return code
}

@(private = "file")
_fail :: proc(pg: ^Program, msg: string, code := 1) -> int {
	_ = write_all(pg.opts.stderr, transmute([]u8)strings.concatenate({"termctl program run: ", msg, "\n"}, context.temp_allocator))
	return code
}
