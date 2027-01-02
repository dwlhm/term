#+build darwin, linux
package wait_host_tests

// Real-OS contract tests for the host wait driver (kqueue on Darwin, poll on
// Linux): level-triggered readiness, timeouts, hangup/invalid fd handling,
// PTY masters, reused fd numbers, many watches, cross-thread and signal-handler
// wakes, armed sources mixed with OS fds, and zero-alloc steady state.

import "core:mem"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import wait "../../.."
import host ".."
import wait_posix "../../posix"

@(init)
_register :: proc "contextless" () {
	host.register()
}

@(private = "file")
_now_ns :: proc() -> i64 {
	return time.tick_now()._nsec
}

@(private = "file")
_ms_since :: proc(start: time.Tick) -> f64 {
	return time.duration_milliseconds(time.tick_since(start))
}

@(private = "file")
_pipe :: proc(t: ^testing.T, loc := #caller_location) -> (r, w: posix.FD, ok: bool) {
	fds: [2]posix.FD
	if !testing.expect(t, posix.pipe(&fds) == .OK, "posix.pipe", loc = loc) do return -1, -1, false
	return fds[0], fds[1], true
}

@(private = "file")
_write :: proc(fd: posix.FD, s: string) {
	_ = posix.write(fd, raw_data(s), uint(len(s)))
}

@(private = "file")
_drain :: proc(fd: posix.FD) -> int {
	buf: [4096]u8
	return int(posix.read(fd, &buf[0], len(buf)))
}

@(private = "file")
_Log :: struct {
	buf:        [32]u8,
	n:          int,
	readable:   int,
	writable:   int,
	ended:      int,
	due:        int,
	end_reason: wait.Ended_Reason,
}

@(private = "file")
_add :: proc(l: ^_Log, c: u8) {
	if l.n < len(l.buf) {
		l.buf[l.n] = c
		l.n += 1
	}
}

@(private = "file")
_told :: proc(l: ^_Log) -> string {
	s := string(l.buf[:l.n])
	l.n = 0
	return s
}

@(private = "file")
_on_ready :: proc(user: rawptr, ev: wait.Event, reason: wait.Ended_Reason) {
	l := (^_Log)(user)
	switch ev {
	case .Readable:
		l.readable += 1
		_add(l, 'r')
	case .Writable:
		l.writable += 1
		_add(l, 'w')
	case .Ended:
		l.ended += 1
		l.end_reason = reason
		_add(l, 'i' if reason == .Invalid else 'h' if reason == .Hangup else 'e')
	}
}

@(private = "file")
_on_due :: proc(user: rawptr) {
	l := (^_Log)(user)
	l.due += 1
	_add(l, 'd')
}

@(private = "file")
_open :: proc(t: ^testing.T, set: ^wait.Poll_Set, capacity: int, loc := #caller_location) -> bool {
	return testing.expect_value(t, wait.init(set, capacity), wait.Error.None, loc = loc)
}

@(private = "file")
_quiet :: proc(t: ^testing.T, set: ^wait.Poll_Set, l: ^_Log, ms: i64, loc := #caller_location) {
	before := l^
	start := time.tick_now()
	wait.wait(set, _now_ns() + ms * 1_000_000)
	testing.expectf(t, _ms_since(start) >= f64(ms) * 0.85, "wait returned after %.0f ms", _ms_since(start), loc = loc)
	testing.expect(t, l^ == before, "a callback ran while quiet", loc = loc)
}

@(test)
test_fd_source_sentinel :: proc(t: ^testing.T) {
	testing.expect(t, !wait.source_valid(wait_posix.fd_source(-1)), "negative fd must be invalid")
	fd0, ok0 := wait_posix.source_fd(wait_posix.fd_source(0))
	testing.expect(t, ok0 && fd0 == 0, "fd 0 must stay distinct from zero sentinel")
	fd_none, ok_none := wait_posix.source_fd({})
	testing.expect(t, !ok_none && fd_none == -1, "zero source must have no fd")
}

@(test)
test_readable_is_level_triggered :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)
	r, w, ok := _pipe(t)
	if !ok do return
	defer { posix.close(r); posix.close(w) }

	l: _Log
	_, err := wait.watch(&set, wait_posix.fd_source(r), _on_ready, &l, {.Readable})
	if !testing.expect_value(t, err, wait.Error.None) do return

	wait.wait(&set, 0)
	testing.expect_value(t, _told(&l), "")

	_write(w, "abc")
	wait.wait(&set, _now_ns() + 1_000_000_000)
	testing.expect_value(t, _told(&l), "r")

	wait.wait(&set, 0) // still unread: reported again
	testing.expect_value(t, _told(&l), "r")

	_drain(r)
	wait.wait(&set, 0)
	testing.expect_value(t, _told(&l), "")
}

@(test)
test_timeout_waits_and_returns_nothing :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)
	r, w, ok := _pipe(t)
	if !ok do return
	defer { posix.close(r); posix.close(w) }

	l: _Log
	_, err := wait.watch(&set, wait_posix.fd_source(r), _on_ready, &l, {.Readable})
	if !testing.expect_value(t, err, wait.Error.None) do return

	t0 := time.tick_now()
	wait.wait(&set, _now_ns() + 60_000_000)
	waited := _ms_since(t0)
	testing.expectf(t, waited >= 50 && waited < 1000, "waited %.0f ms", waited)
	testing.expect_value(t, _told(&l), "")
}

@(test)
test_dropped_interest_is_not_reported :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)
	r, w, ok := _pipe(t)
	if !ok do return
	defer { posix.close(r); posix.close(w) }

	_write(w, "pending")
	l: _Log
	id, err := wait.watch(&set, wait_posix.fd_source(r), _on_ready, &l, {.Readable})
	if !testing.expect_value(t, err, wait.Error.None) do return

	wait.wait(&set, 0)
	testing.expect_value(t, _told(&l), "r")

	wait.set_want(&set, id, {}) // paused
	_quiet(t, &set, &l, 80)

	wait.unwatch(&set, id) // removed
	_quiet(t, &set, &l, 80)

	_, err = wait.watch(&set, wait_posix.fd_source(r), _on_ready, &l, {.Readable})
	if !testing.expect_value(t, err, wait.Error.None) do return
	wait.wait(&set, 0)
	testing.expect_value(t, _told(&l), "r")
}

@(test)
test_writable_and_hangup :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)

	sv: [2]posix.FD
	if !testing.expect(t, posix.socketpair(.UNIX, .STREAM, .IP, &sv) == .OK, "socketpair") do return
	defer posix.close(sv[0])

	l: _Log
	_, err := wait.watch(&set, wait_posix.fd_source(sv[0]), _on_ready, &l, {.Readable, .Writable})
	if !testing.expect_value(t, err, wait.Error.None) do return

	wait.wait(&set, 0)
	testing.expect_value(t, _told(&l), "w")

	_write(sv[1], "last")
	posix.close(sv[1])
	wait.wait(&set, _now_ns() + 1_000_000_000)
	testing.expect_value(t, _told(&l), "rh")
	testing.expect_value(t, l.end_reason, wait.Ended_Reason.Hangup)

	buf: [8]u8
	testing.expect_value(t, posix.read(sv[0], &buf[0], len(buf)), 4)
	testing.expect_value(t, string(buf[:4]), "last")

	_quiet(t, &set, &l, 80) // ended watch was removed
}

@(test)
test_pty_master_reports_output_then_hangup :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)

	master := posix.posix_openpt({.RDWR, .NOCTTY})
	if !testing.expect(t, master >= 0, "posix_openpt") do return
	defer posix.close(master)
	posix.grantpt(master)
	posix.unlockpt(master)
	slave := posix.open(posix.ptsname(master), {.RDWR, .NOCTTY})
	if !testing.expect(t, slave >= 0, "open slave") do return

	l: _Log
	id, err := wait.watch(&set, wait_posix.fd_source(master), _on_ready, &l, {.Readable, .Writable})
	if !testing.expect_value(t, err, wait.Error.None) do return

	wait.wait(&set, 0)
	testing.expect_value(t, _told(&l), "w")

	_write(slave, "out")
	wait.set_want(&set, id, {.Readable})
	wait.wait(&set, _now_ns() + 1_000_000_000)
	testing.expect_value(t, _told(&l), "r")
	_drain(master)

	posix.close(slave)
	wait.wait(&set, _now_ns() + 1_000_000_000)
	testing.expect(t, l.ended == 1 && l.end_reason == .Hangup, "closing the slave ends the master watch with Hangup")
}

@(test)
test_reused_fd_number_is_registered_again :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)

	r1, w1, ok1 := _pipe(t)
	if !ok1 do return
	l: _Log
	_, err := wait.watch(&set, wait_posix.fd_source(r1), _on_ready, &l, {.Readable})
	if !testing.expect_value(t, err, wait.Error.None) do return
	wait.wait(&set, 0)
	testing.expect_value(t, _told(&l), "")

	// Close without telling the set: on kqueue the kernel drops its knote.
	posix.close(r1)
	posix.close(w1)
	r2, w2, ok2 := _pipe(t)
	if !ok2 do return
	defer { posix.close(r2); posix.close(w2) }
	testing.expect_value(t, r2, r1) // lowest free fd number comes back

	_write(w2, "new")
	wait.wait(&set, _now_ns() + 1_000_000_000)
	testing.expect_value(t, _told(&l), "r")
}

@(test)
test_closed_fd_is_invalid_and_unwatched :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)

	r, w, ok := _pipe(t)
	if !ok do return
	defer posix.close(w)

	l: _Log
	_, err := wait.watch(&set, wait_posix.fd_source(r), _on_ready, &l, {.Readable})
	if !testing.expect_value(t, err, wait.Error.None) do return

	posix.close(r)
	t0 := time.tick_now()
	wait.wait(&set, _now_ns() + 5_000_000_000)
	testing.expectf(t, _ms_since(t0) < 1000, "invalid fd waited %.0f ms", _ms_since(t0))
	testing.expect_value(t, _told(&l), "i")
	testing.expect_value(t, l.end_reason, wait.Ended_Reason.Invalid)
	testing.expect_value(t, l.readable, 0)

	_quiet(t, &set, &l, 150)
}

@(test)
test_many_fds_report_their_own_index :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	N :: 200
	set: wait.Poll_Set
	if !_open(t, &set, N) do return
	defer wait.destroy(&set)

	rs, ws: [N]posix.FD
	logs: [N]_Log
	ids: [N]wait.Watch
	for i in 0 ..< N {
		ok: bool
		rs[i], ws[i], ok = _pipe(t)
		if !ok do return
		id, err := wait.watch(&set, wait_posix.fd_source(rs[i]), _on_ready, &logs[i], {.Readable})
		if !testing.expect_value(t, err, wait.Error.None) do return
		ids[i] = id
	}
	defer for i in 0 ..< N { posix.close(rs[i]); posix.close(ws[i]) }

	for i := 0; i < N; i += 3 do _write(ws[i], "x")
	wait.wait(&set, _now_ns() + 1_000_000_000)
	ready := 0
	for i in 0 ..< N {
		got := logs[i].readable > 0
		testing.expectf(t, got == (i % 3 == 0), "fd %d: readable=%d", i, logs[i].readable)
		if got do ready += 1
		logs[i] = {}
	}
	testing.expect_value(t, ready, (N + 2) / 3)

	// Shrink the set (unwatch every even fd): no stale reports from removed ones.
	for i := 0; i < N; i += 2 do wait.unwatch(&set, ids[i])
	wait.wait(&set, 0)
	ready_after, want_after := 0, 0
	for i in 0 ..< N {
		expected := (i % 2 == 1) && (i % 3 == 0)
		if expected do want_after += 1
		got := logs[i].readable > 0
		testing.expectf(t, got == expected, "after shrink fd %d: readable=%d", i, logs[i].readable)
		if got do ready_after += 1
	}
	testing.expect_value(t, ready_after, want_after)
}

@(test)
test_watch_deadline_on_real_driver :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)

	r, w, ok := _pipe(t)
	if !ok do return
	defer { posix.close(r); posix.close(w) }

	l: _Log
	t0 := time.tick_now()
	id, err := wait.watch(&set, wait_posix.fd_source(r), _on_ready, &l, {}, _now_ns() + 50_000_000, _on_due)
	if !testing.expect_value(t, err, wait.Error.None) do return

	wait.wait(&set, _now_ns() + 1_000_000_000)
	took := _ms_since(t0)
	testing.expectf(t, took >= 45 && took < 900, "deadline fired after %.0f ms", took)
	testing.expect_value(t, _told(&l), "d")
	_quiet(t, &set, &l, 80)

	wait.set_due(&set, id, _now_ns() + 50_000_000)
	wait.set_due(&set, id, 0)
	_quiet(t, &set, &l, 80)

	_write(w, "x")
	wait.set_want(&set, id, {.Readable})
	wait.wait(&set, _now_ns() + 1_000_000_000)
	testing.expect_value(t, _told(&l), "r")
}

@(test)
test_poke_from_another_thread_wakes_wait :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)

	th := thread.create_and_start_with_poly_data(&set, proc(s: ^wait.Poll_Set) {
		time.sleep(30 * time.Millisecond)
		wait.poke(s)
	})
	defer {
		thread.join(th)
		thread.destroy(th)
	}

	t0 := time.tick_now()
	wait.wait(&set, _now_ns() + 5_000_000_000)
	took := _ms_since(t0)
	testing.expectf(t, took >= 20 && took < 1000, "poke woke wait after %.0f ms", took)
	testing.expect(t, wait.woken(&set), "woken must be true after poke")
	testing.expect(t, !wait.woken(&set), "woken must be true only once")

	// Wake pipe must be drained: next wait sleeps through.
	t1 := time.tick_now()
	wait.wait(&set, _now_ns() + 100_000_000)
	testing.expectf(t, _ms_since(t1) >= 85, "wake was not drained: waited %.0f ms", _ms_since(t1))
	testing.expect(t, !wait.woken(&set), "spurious wake after drain")
}

@(private = "file")
_poked_tok: uintptr

@(private = "file")
_on_sigusr1 :: proc "c" (_: posix.Signal) {
	tok := wait.Wake_Token{_raw = sync.atomic_load(&_poked_tok)}
	wait.wake_signal(tok)
}

@(test)
test_ten_thousand_pokes_from_a_signal_handler :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)

	sync.atomic_store(&_poked_tok, wait.wake_token(&set)._raw)
	act := posix.sigaction_t{sa_handler = _on_sigusr1, sa_flags = {.RESTART}}
	posix.sigemptyset(&act.sa_mask)
	old: posix.sigaction_t
	if !testing.expect(t, posix.sigaction(.SIGUSR1, &act, &old) == .OK, "sigaction install") do return
	defer {
		mask, prev_mask: posix.sigset_t
		posix.sigemptyset(&mask)
		posix.sigaddset(&mask, .SIGUSR1)
		posix.pthread_sigmask(.BLOCK, &mask, &prev_mask)
		sync.atomic_store(&_poked_tok, 0)
		posix.sigaction(.SIGUSR1, &old, nil)
		posix.pthread_sigmask(.SETMASK, &prev_mask, nil)
	}

	for _ in 0 ..< 10_000 do posix.raise(.SIGUSR1)
	t0 := time.tick_now()
	wait.wait(&set, _now_ns() + 1_000_000_000)
	testing.expectf(t, _ms_since(t0) < 100, "poked set waited %.0f ms", _ms_since(t0))
	testing.expect(t, wait.woken(&set), "woken is false after signal pokes")
	testing.expect(t, !wait.woken(&set), "woken is true twice")

	t1 := time.tick_now()
	wait.wait(&set, _now_ns() + 150_000_000)
	testing.expectf(t, _ms_since(t1) >= 130, "wake not drained: waited %.0f ms", _ms_since(t1))
}

@(private = "file")
_stress_tok: uintptr

@(private = "file")
_stress_stop: bool

@(private = "file")
_stress_pokes: i64

@(private = "file")
_on_stress_sigusr1 :: proc "c" (_: posix.Signal) {
	raw := sync.atomic_load(&_stress_tok)
	if raw != 0 {
		wait.wake_signal({_raw = raw})
		sync.atomic_add(&_stress_pokes, 1)
	}
}

@(private = "file")
_stress_spammer :: proc(owner: posix.pthread_t) {
	for !sync.atomic_load(&_stress_stop) {
		posix.pthread_kill(owner, .SIGUSR1)
	}
}

@(test)
test_signal_teardown_stress :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	sync.atomic_store(&_stress_tok, 0)
	sync.atomic_store(&_stress_stop, false)
	sync.atomic_store(&_stress_pokes, 0)

	sig_mask, orig_mask: posix.sigset_t
	posix.sigemptyset(&sig_mask)
	posix.sigaddset(&sig_mask, .SIGUSR1)
	posix.pthread_sigmask(.BLOCK, &sig_mask, &orig_mask)

	ign := posix.sigaction_t{sa_handler = auto_cast posix.SIG_IGN}
	posix.sigemptyset(&ign.sa_mask)
	saved_orig: posix.sigaction_t
	if !testing.expect(t, posix.sigaction(.SIGUSR1, &ign, &saved_orig) == .OK, "sigaction SIG_IGN") {
		posix.pthread_sigmask(.SETMASK, &orig_mask, nil)
		return
	}
	defer {
		posix.pthread_sigmask(.BLOCK, &sig_mask, nil)
		posix.sigaction(.SIGUSR1, &saved_orig, nil)
		posix.pthread_sigmask(.SETMASK, &orig_mask, nil)
	}

	th := thread.create_and_start_with_poly_data(posix.pthread_self(), _stress_spammer)
	defer {
		sync.atomic_store(&_stress_stop, true)
		thread.join(th)
		thread.destroy(th)
	}
	posix.pthread_sigmask(.UNBLOCK, &sig_mask, nil)

	deadline := time.tick_add(time.tick_now(), 300 * time.Millisecond)
	iters, stray := 0, 0
	for time.tick_now()._nsec < deadline._nsec {
		set: wait.Poll_Set
		if !_open(t, &set, 8) do return
		sync.atomic_store(&_stress_tok, wait.wake_token(&set)._raw)

		act := posix.sigaction_t{sa_handler = _on_stress_sigusr1, sa_flags = {.RESTART}}
		posix.sigemptyset(&act.sa_mask)
		old: posix.sigaction_t
		if !testing.expect(t, posix.sigaction(.SIGUSR1, &act, &old) == .OK, "sigaction install") do return

		wait.wait(&set, _now_ns() + 2_000_000)

		// Contract teardown: block -> clear atomic token -> restore -> unblock -> destroy
		posix.pthread_sigmask(.BLOCK, &sig_mask, nil)
		sync.atomic_store(&_stress_tok, 0)
		posix.sigaction(.SIGUSR1, &old, nil)
		posix.pthread_sigmask(.UNBLOCK, &sig_mask, nil)
		wait.destroy(&set)

		// Sentinel pipe reusing closed fds must receive 0 stray bytes.
		sentinel: [2]posix.FD
		if posix.pipe(&sentinel) == .OK {
			_ = posix.fcntl(sentinel[0], .SETFL, posix.fcntl(sentinel[0], .GETFL) | posix.O_NONBLOCK)
			b: u8
			if posix.read(sentinel[0], &b, 1) > 0 do stray += 1
			posix.close(sentinel[0])
			posix.close(sentinel[1])
		}
		iters += 1
	}

	testing.expect(t, iters > 0, "stress loop ran 0 iterations")
	testing.expect(t, sync.atomic_load(&_stress_pokes) > 0, "stress loop received 0 signal pokes")
	testing.expect_value(t, stray, 0)
}

@(private = "file")
_Atomic_Armed :: struct {
	waker: uintptr, // atomic Wake_Token._raw
	ready: u8,      // atomic transmute(u8)wait.Want
}

@(private = "file")
_ATOMIC_ARMED_OPS := wait.Source_Ops{
	arm = proc(raw: uintptr, waker: wait.Wake_Token, want: wait.Want) -> (wait.Want, wait.Ended_Reason, wait.Error) {
		a := (^_Atomic_Armed)(raw)
		sync.atomic_store(&a.waker, waker._raw)
		r := transmute(wait.Want)sync.atomic_load(&a.ready)
		return r, .None, .None
	},
	disarm = proc(raw: uintptr) {
		a := (^_Atomic_Armed)(raw)
		sync.atomic_store(&a.waker, 0)
	},
}

@(test)
test_armed_source_mixed_with_os_fd :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	defer wait.destroy(&set)

	r, w, ok := _pipe(t)
	if !ok do return
	defer { posix.close(r); posix.close(w) }

	armed: _Atomic_Armed
	lp, la: _Log
	_, err1 := wait.watch(&set, wait_posix.fd_source(r), _on_ready, &lp, {.Readable})
	_, err2 := wait.watch(&set, wait.source_make(&_ATOMIC_ARMED_OPS, uintptr(&armed)), _on_ready, &la, {.Readable})
	if !testing.expect_value(t, err1, wait.Error.None) do return
	if !testing.expect_value(t, err2, wait.Error.None) do return

	// Case 1: armed source already ready -> OS driver sleeps 0 ms and still reports pipe.
	_write(w, "p")
	sync.atomic_store(&armed.ready, transmute(u8)wait.Want{.Readable})
	t0 := time.tick_now()
	wait.wait(&set, _now_ns() + 5_000_000_000)
	testing.expectf(t, _ms_since(t0) < 200, "ready armed source blocked for %.0f ms", _ms_since(t0))
	testing.expect_value(t, _told(&lp), "r")
	testing.expect_value(t, _told(&la), "r")

	// Case 2: armed source becomes ready on another thread and signals waker.
	_drain(r)
	sync.atomic_store(&armed.ready, 0)
	th := thread.create_and_start_with_poly_data(&armed, proc(a: ^_Atomic_Armed) {
		time.sleep(30 * time.Millisecond)
		sync.atomic_store(&a.ready, transmute(u8)wait.Want{.Readable})
		tok := wait.Wake_Token{_raw = sync.atomic_load(&a.waker)}
		wait.wake_signal(tok)
	})
	defer {
		thread.join(th)
		thread.destroy(th)
	}

	t1 := time.tick_now()
	wait.wait(&set, _now_ns() + 5_000_000_000)
	took := _ms_since(t1)
	testing.expectf(t, took >= 20 && took < 1000, "armed wake took %.0f ms", took)
	testing.expect_value(t, _told(&lp), "")
	testing.expect_value(t, _told(&la), "r")
}

@(test)
test_zero_alloc_steady_state_on_host_driver :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	r, w, ok := _pipe(t)
	if !ok {
		wait.destroy(&set)
		return
	}
	defer { posix.close(r); posix.close(w) }
	_write(w, "x")

	l: _Log
	before := track.total_allocation_count
	for _ in 0 ..< 50 {
		id, err := wait.watch(&set, wait_posix.fd_source(r), _on_ready, &l, {.Readable})
		if !testing.expect_value(t, err, wait.Error.None) do break
		wait.poke(&set)
		wait.wait(&set, 0)
		_ = wait.woken(&set)
		wait.unwatch(&set, id)
	}
	testing.expect_value(t, track.total_allocation_count, before)

	wait.destroy(&set)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_host_stream_pipe_dup_nonblocking_and_wait_one :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	r, w, ok := _pipe(t)
	if !ok do return
	defer { posix.close(r); posix.close(w) }

	// Borrowed streams over pipe ends: pipe is tty_or_pipe, not tty.
	rs := wait_posix.fd_stream(r, owned = false)
	ws := wait_posix.fd_stream(w, owned = false)
	testing.expect(t, wait.stream_valid(rs) && wait.stream_valid(ws), "valid streams")
	testing.expect(t, !wait.stream_is_tty(rs) && wait.stream_is_tty_or_pipe(rs), "pipe detection")
	testing.expect_value(t, wait.stream_set_nonblocking(rs, true), wait.Error.None)

	// Non-blocking read on empty pipe -> would_block.
	buf: [32]u8
	n, eof, wb, err := wait.stream_read(rs, buf[:])
	testing.expect(t, n == 0 && !eof && wb && err == .None, "empty non-blocking pipe would_block")

	// wait_one times out cleanly when no data arrives.
	ready, reason, st := wait.wait_one(wait.stream_wait_source(rs), {.Readable}, 15)
	testing.expect(t, st == .Timeout && ready == {} && reason == .None, "wait_one timeout")

	// Dup creates an owned CLOEXEC fd; closing borrowed rs leaves r usable via dup.
	dup_r, derr := wait.stream_dup(rs)
	if !testing.expect(t, derr == .None && wait.stream_valid(dup_r), "stream_dup ok") do return
	defer wait.stream_close(&dup_r)
	if dfd, dok := wait_posix.stream_fd(dup_r); testing.expect(t, dok, "dup stream_fd") {
		fd_flags := posix.fcntl(dfd, .GETFD)
		testing.expect(t, fd_flags & posix.FD_CLOEXEC != 0, "dup fd is CLOEXEC")
	}
	wait.stream_close(&rs) // borrowed: must not close r!
	testing.expect(t, !wait.stream_valid(rs), "borrowed cleared")

	// Write via stream_write_all, wait_one reports Readable, read gets exact bytes.
	testing.expect_value(t, wait.stream_write_all(ws, transmute([]u8)string("stream-ok")), wait.Error.None)
	ready, reason, st = wait.wait_one(wait.stream_wait_source(dup_r), {.Readable}, 1000)
	testing.expect(t, st == .Ready && .Readable in ready && reason == .None, "wait_one readable")
	n, eof, wb, err = wait.stream_read(dup_r, buf[:])
	testing.expect(t, n == 9 && !eof && !wb && err == .None && string(buf[:n]) == "stream-ok", "read bytes")

	// std_stream returns valid borrowed handles for In/Out/Err.
	testing.expect(t, wait.stream_valid(wait.std_stream(.In)), "std_stream(.In)")
	testing.expect(t, wait.stream_valid(wait.std_stream(.Out)), "std_stream(.Out)")
	testing.expect(t, wait.stream_valid(wait.std_stream(.Err)), "std_stream(.Err)")

	// last_os_error_text returns "" when errno == .NONE, and non-empty after a failing syscall.
	posix.errno(.NONE)
	ebuf: [64]u8
	testing.expect_value(t, wait.last_os_error_text(ebuf[:]), "")
	_ = posix.close(posix.FD(-1))
	testing.expect(t, len(wait.last_os_error_text(ebuf[:])) > 0, "last_os_error_text non-empty")

	// wait_one normalizes timeout_ms < -1 to infinite wait (no EINVAL on Darwin/BSD)
	// and reports Hangup when write end closes.
	testing.expect_value(t, wait.stream_write_all(ws, transmute([]u8)string("z")), wait.Error.None)
	r_neg, re_neg, st_neg := wait.wait_one(wait.stream_wait_source(dup_r), {.Readable}, -2)
	testing.expect(t, st_neg == .Ready && .Readable in r_neg && re_neg == .None, "wait_one timeout_ms < -1 succeeds")
	n, eof, wb, err = wait.stream_read(dup_r, buf[:])
	testing.expect(t, n == 1 && !eof && !wb && err == .None, "read z")

	// Closing write end -> wait_one reports Hangup and stream_read reports EOF.
	r2, w2, ok2 := _pipe(t)
	if ok2 {
		defer posix.close(r2)
		posix.close(w2)
		r2s := wait_posix.fd_stream(r2, owned = false)
		_, re_hup, st_hup := wait.wait_one(wait.stream_wait_source(r2s), {.Readable}, 100)
		testing.expect(t, st_hup == .Ready && re_hup == .Hangup, "closed peer reports Hangup")
		rn2, reof2, _, rerr2 := wait.stream_read(r2s, buf[:])
		testing.expect(t, rn2 == 0 && reof2 && rerr2 == .None, "closed peer reads EOF")
	}
}
