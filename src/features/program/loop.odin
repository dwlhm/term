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
import lua "../../platform/lua"

PROGRAM_GRACE :: 5 * time.Second
EXIT_STOPPED :: 5 // cancelled (the exit code a cancelled program ends with too)

@(private = "file")
_sig_pipe: [2]posix.FD
@(private = "file")
_sig_count: i32 // ^C and SIGTERM so far (the handler adds; atomic)
@(private = "file")
_grace: time.Tick // the first one's deadline to end
@(private = "file")
_cancelled: bool // the kernel was told (it cancels the program)

@(private = "file")
Signals :: struct {
	int_old, term_old, pipe_old: posix.sigaction_t,
}

@(private = "file")
_on_signal :: proc "c" (sig: posix.Signal) {
	intrinsics.atomic_add(&_sig_count, 1)
	b := u8(1)
	_ = posix.write(_sig_pipe[1], &b, 1)
}

@(private = "file")
_signals_install :: proc(s: ^Signals) -> bool {
	if posix.pipe(&_sig_pipe) != .OK do return false
	_sig_count, _grace, _cancelled = 0, {}, false
	for fd in _sig_pipe {
		_ = posix.fcntl(fd, .SETFL, posix.fcntl(fd, .GETFL) | posix.O_NONBLOCK)
		_ = posix.fcntl(fd, .SETFD, posix.FD_CLOEXEC)
	}
	act := posix.sigaction_t{sa_handler = _on_signal}
	posix.sigemptyset(&act.sa_mask)
	ign := posix.sigaction_t{sa_handler = auto_cast posix.SIG_IGN}
	posix.sigaction(.SIGINT, &act, &s.int_old)
	posix.sigaction(.SIGTERM, &act, &s.term_old)
	posix.sigaction(.SIGPIPE, &ign, &s.pipe_old) // a closed output is a write error, not death
	return true
}

@(private = "file")
_signals_restore :: proc(s: ^Signals) {
	posix.sigaction(.SIGINT, &s.int_old, nil)
	posix.sigaction(.SIGTERM, &s.term_old, nil)
	posix.sigaction(.SIGPIPE, &s.pipe_old, nil)
	posix.close(_sig_pipe[0])
	posix.close(_sig_pipe[1])
	_sig_count, _grace = 0, {} // a later program starts afresh
}

// program_loop resumes T (the kernel's root: M.run and its 3 arguments)
// until it returns (exit code, stdout text, stderr text).
program_loop :: proc(pg: ^Program, T: ^lua.State) -> int {
	sig: Signals
	if !_signals_install(&sig) do return _fail(pg, "cannot install signal handlers")
	defer _signals_restore(&sig)
	nargs := c.int(3)
	for {
		nres: c.int
		vm_slice_begin(pg.vm)
		status := lua.resume(T, nil, nargs, &nres)
		vm_slice_end(pg.vm)
		if status == lua.OK do return _finish(pg, T, nres)
		if status != lua.YIELD do return _fail(pg, lua.tostring(T, -1))
		lua.pop(T, nres)
		events := _wait(pg)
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

// _wait blocks until an op ends, a signal comes, or nothing can wake Lua.
@(private = "file")
_wait :: proc(pg: ^Program) -> (ev: Events) {
	if len(pg.done) > 0 do return
	if len(pg.ops) == 0 && _sig_count == 0 {
		ev.deadlock = true
		return
	}
	for len(pg.done) == 0 && !ev.signal {
		fds: [3 + ADAPTERS_MAX]posix.pollfd
		fds[0] = {fd = _sig_pipe[0], events = {.IN}}
		core_due: time.Tick
		nfds := 1
		if pg.core_open {
			fds[nfds], core_due, _ = ipc.client_pollfd(&pg.core)
			nfds += 1
		}
		input_at := -1
		if _has_input(pg) {
			fds[nfds], input_at = {fd = pg.opts.stdin, events = {.IN}}, nfds
			nfds += 1
		}
		nfds = adapters_pollfds(pg, fds[:], nfds)
		_ = posix.poll(raw_data(fds[:]), posix.nfds_t(nfds), _timeout_ms(pg, _grace, core_due))
		if .IN in fds[0].revents {
			buf: [16]u8
			_ = posix.read(_sig_pipe[0], raw_data(buf[:]), len(buf))
		}
		if _sig_count > 0 && !_cancelled {
			_cancelled, ev.signal = true, true
		}
		if _stop_due() {
			ev.stop = true
			return
		}
		core_pump(pg) // also its keepalive, when due
		adapters_pump(pg)
		if input_at > 0 && fds[input_at].revents & {.IN, .HUP, .ERR} != {} do ops_read_input(pg)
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
	if pg.raw do pty.tty_raw_exit(pg.opts.stdin, &pg.tty)
	_ = _fail(pg, STOPPED)
	adapters_kill(pg)
	posix._exit(EXIT_STOPPED)
}

@(private = "file")
_has_input :: proc(pg: ^Program) -> bool {
	for op in pg.ops do if op.kind == .Input do return true
	return false
}

// _timeout_ms: until the nearest deadline (an op's, the grace or the core
// link's keepalive), -1: none.
@(private = "file")
_timeout_ms :: proc(pg: ^Program, grace, core_due: time.Tick) -> c.int {
	next := grace
	if core_due != {} && (next == {} || time.tick_diff(core_due, next) > 0) do next = core_due
	for op in pg.ops {
		if op.deadline == {} do continue
		if next == {} || time.tick_diff(op.deadline, next) > 0 do next = op.deadline
	}
	if next == {} do return -1
	left := time.tick_diff(time.tick_now(), next)
	return c.int(max(0, (left + time.Millisecond - 1) / time.Millisecond))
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
	_ = write_all(pg.opts.stderr, transmute([]u8)strings.concatenate({"termctl run: ", msg, "\n"}, context.temp_allocator))
	return code
}
