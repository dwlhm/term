package ipc_contract

// P27, P28: Poll_Set. A watched fd closed under the set ends once and is
// forgotten; a watch waits for what its Fd_Want names (readable, writable, or
// nothing while paused); pokes from a signal handler never block and wake
// exactly once.

import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import ipc "../"

@(private = "file")
_Ready :: struct {
	ended, other, writable, due: int,
	reason:                      ipc.Ended_Reason, // of the last event
}

@(private = "file")
_count :: proc(data: rawptr, ev: ipc.Fd_Event, reason: ipc.Ended_Reason) {
	r := (^_Ready)(data)
	r.reason = reason
	switch ev {
	case .Ended:    r.ended += 1
	case .Writable: r.writable += 1
	case .Readable: r.other += 1
	}
}

@(private = "file")
_count_due :: proc(data: rawptr) { (^_Ready)(data).due += 1 }

// _quiet: a wait of ms with nothing due sleeps it through and calls nothing.
@(private = "file")
_quiet :: proc(t: ^testing.T, set: ^ipc.Poll_Set, r: ^_Ready, ms: i64, loc := #caller_location) {
	before := r^
	start := time.tick_now()
	ipc.poll_set_wait(set, now_ns() + ms * 1_000_000)
	testing.expectf(t, ms_since(start) >= f64(ms) * 0.9, "the wait returned after %.0f ms", ms_since(start), loc = loc)
	testing.expect(t, r^ == before, "a callback ran for an fd nobody waits on", loc = loc)
}

@(test)
test_P27_watched_fd_closed_under_the_set :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: ipc.Poll_Set
	if !expect_ok(t, ipc.poll_set_init(&set, 8), "poll_set_init") do return
	defer ipc.poll_set_destroy(&set)
	p: [2]posix.FD
	posix.pipe(&p)
	defer posix.close(p[1])
	r: _Ready
	_, err := ipc.poll_set_watch(&set, p[0], _count, &r)
	if !expect_ok(t, err, "poll_set_watch") do return
	posix.close(p[0])
	ipc.poll_set_wait(&set, now_ns() + 1_000_000_000)
	testing.expect_value(t, r.ended, 1)
	testing.expect_value(t, r.reason, ipc.Ended_Reason.Invalid)
	testing.expect_value(t, r.other, 0)
	start := time.tick_now()
	ipc.poll_set_wait(&set, now_ns() + 200_000_000)
	testing.expectf(t, ms_since(start) >= 180, "poll_set_wait returned after %.0f ms with nothing to do", ms_since(start))
	testing.expect_value(t, r.ended, 1)
}

@(test)
test_P27_watch_waits_for_writable :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: ipc.Poll_Set
	if !expect_ok(t, ipc.poll_set_init(&set, 8), "poll_set_init") do return
	defer ipc.poll_set_destroy(&set)
	p: [2]posix.FD
	posix.pipe(&p)
	defer { posix.close(p[0]); posix.close(p[1]) }
	r: _Ready
	id, err := ipc.poll_set_watch(&set, p[1], _count, &r, {.Writable})
	if !expect_ok(t, err, "poll_set_watch") do return
	ipc.poll_set_wait(&set, now_ns() + 1_000_000_000)
	testing.expect(t, r.writable >= 1 && r.other == 0, "an empty pipe's write end did not report Writable")
	ipc.poll_set_want(&set, id, {})
	_quiet(t, &set, &r, 200)
}

@(test)
test_P27_want_nothing_pauses_a_readable_fd :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: ipc.Poll_Set
	if !expect_ok(t, ipc.poll_set_init(&set, 8), "poll_set_init") do return
	defer ipc.poll_set_destroy(&set)
	p: [2]posix.FD
	posix.pipe(&p)
	defer { posix.close(p[0]); posix.close(p[1]) }
	b := u8('x')
	posix.write(p[1], &b, 1) // input waits, unread
	r: _Ready
	id, err := ipc.poll_set_watch(&set, p[0], _count, &r)
	if !expect_ok(t, err, "poll_set_watch") do return
	ipc.poll_set_want(&set, id, {})
	_quiet(t, &set, &r, 200)
	ipc.poll_set_want(&set, id, {.Readable})
	ipc.poll_set_wait(&set, now_ns() + 1_000_000_000)
	testing.expect_value(t, r.other, 1)
}

// A peer that wrote and left: the input comes first, then one Ended that says
// why, and the fd is still the caller's to read and close.
@(test)
test_P27_hangup_gives_input_then_its_reason :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: ipc.Poll_Set
	if !expect_ok(t, ipc.poll_set_init(&set, 8), "poll_set_init") do return
	defer ipc.poll_set_destroy(&set)
	p: [2]posix.FD
	posix.pipe(&p)
	defer posix.close(p[0])
	b := u8('x')
	posix.write(p[1], &b, 1)
	posix.close(p[1])
	r: _Ready
	_, err := ipc.poll_set_watch(&set, p[0], _count, &r)
	if !expect_ok(t, err, "poll_set_watch") do return
	ipc.poll_set_wait(&set, now_ns() + 1_000_000_000)
	testing.expect_value(t, r.other, 1)
	testing.expect_value(t, r.ended, 1)
	testing.expect_value(t, r.reason, ipc.Ended_Reason.Hangup)
	testing.expect_value(t, posix.read(p[0], &b, 1), 1)
	_quiet(t, &set, &r, 200)
}

// A watch's deadline runs once, also while it is paused, leaves the watch in
// place, and can be moved or taken away.
@(test)
test_P27_watch_deadline :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: ipc.Poll_Set
	if !expect_ok(t, ipc.poll_set_init(&set, 8), "poll_set_init") do return
	defer ipc.poll_set_destroy(&set)
	p: [2]posix.FD
	posix.pipe(&p)
	defer { posix.close(p[0]); posix.close(p[1]) }
	r: _Ready
	start := time.tick_now()
	id, err := ipc.poll_set_watch(&set, p[0], _count, &r, {}, now_ns() + 50_000_000, _count_due)
	if !expect_ok(t, err, "poll_set_watch") do return
	ipc.poll_set_wait(&set, now_ns() + 1_000_000_000)
	took := ms_since(start)
	testing.expectf(t, took >= 45 && took < 900, "the deadline ended the wait after %.0f ms", took)
	testing.expect_value(t, r.due, 1)
	_quiet(t, &set, &r, 100)

	ipc.poll_set_due(&set, id, now_ns() + 50_000_000)
	ipc.poll_set_wait(&set, now_ns() + 1_000_000_000)
	testing.expect_value(t, r.due, 2)
	ipc.poll_set_due(&set, id, now_ns() + 50_000_000)
	ipc.poll_set_due(&set, id, 0)
	_quiet(t, &set, &r, 100)

	b := u8('x')
	posix.write(p[1], &b, 1)
	ipc.poll_set_want(&set, id, {.Readable})
	ipc.poll_set_wait(&set, now_ns() + 1_000_000_000)
	testing.expect_value(t, r.other, 1)

	ipc.poll_set_due(&set, id, now_ns() + 50_000_000)
	ipc.poll_set_unwatch(&set, id)
	ipc.poll_set_due(&set, id, now_ns() + 50_000_000) // a stale id changes nothing
	_quiet(t, &set, &r, 100)
}

@(test)
test_P27_deadline_needs_a_callback :: proc(t: ^testing.T) {
	set: ipc.Poll_Set
	if !expect_ok(t, ipc.poll_set_init(&set, 8), "poll_set_init") do return
	defer ipc.poll_set_destroy(&set)
	p: [2]posix.FD
	posix.pipe(&p)
	defer { posix.close(p[0]); posix.close(p[1]) }
	r: _Ready
	_, err := ipc.poll_set_watch(&set, p[0], _count, &r, {}, now_ns() + 50_000_000)
	testing.expect_value(t, err.kind, ipc.Error_Kind.Bad_Opts)
	id, ok := ipc.poll_set_watch(&set, p[0], _count, &r, {})
	if !expect_ok(t, ok, "poll_set_watch") do return
	ipc.poll_set_due(&set, id, now_ns() + 50_000_000) // no on_due: nothing to run
	_quiet(t, &set, &r, 100)
}

@(private = "file")
_poked_fd: posix.FD = -1

@(private = "file")
_poke :: proc "c" (sig: posix.Signal) {
	saved := posix.errno()
	ipc.poll_set_poke_fd(sync.atomic_load(&_poked_fd))
	posix.errno(saved)
}

@(test)
test_P28_ten_thousand_pokes_from_a_signal_handler :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: ipc.Poll_Set
	if !expect_ok(t, ipc.poll_set_init(&set, 8), "poll_set_init") do return
	defer ipc.poll_set_destroy(&set)
	sync.atomic_store(&_poked_fd, ipc.poll_set_wake_fd(&set))
	act := posix.sigaction_t{sa_handler = _poke, sa_flags = {.RESTART}}
	posix.sigemptyset(&act.sa_mask)
	old: posix.sigaction_t
	if !testing.expect(t, posix.sigaction(.SIGUSR1, &act, &old) == .OK, "sigaction install") do return
	defer {
		mask, prev_mask: posix.sigset_t
		posix.sigemptyset(&mask)
		posix.sigaddset(&mask, .SIGUSR1)
		posix.pthread_sigmask(.BLOCK, &mask, &prev_mask)
		sync.atomic_store(&_poked_fd, posix.FD(-1))
		posix.sigaction(.SIGUSR1, &old, nil)
		posix.pthread_sigmask(.SETMASK, &prev_mask, nil)
	}
	for _ in 0 ..< 10_000 do posix.raise(.SIGUSR1)
	start := time.tick_now()
	ipc.poll_set_wait(&set, now_ns() + 1_000_000_000)
	testing.expectf(t, ms_since(start) < 100, "a poked set waited %.0f ms", ms_since(start))
	testing.expect(t, ipc.poll_set_woken(&set), "poll_set_woken is false after pokes")
	testing.expect(t, !ipc.poll_set_woken(&set), "poll_set_woken is true twice")
	start = time.tick_now()
	ipc.poll_set_wait(&set, now_ns() + 200_000_000)
	testing.expectf(t, ms_since(start) >= 180, "the wake was not drained: waited %.0f ms", ms_since(start))
}

@(test)
test_P28_poke_fd_wakes_waiting_set :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: ipc.Poll_Set
	if !expect_ok(t, ipc.poll_set_init(&set, 8), "poll_set_init") do return
	defer ipc.poll_set_destroy(&set)
	fd := ipc.poll_set_wake_fd(&set)
	testing.expect(t, fd >= 0, "poll_set_wake_fd returned invalid fd for open set")
	ipc.poll_set_poke_fd(fd)
	start := time.tick_now()
	ipc.poll_set_wait(&set, now_ns() + 1_000_000_000)
	testing.expectf(t, ms_since(start) < 100, "poll_set_poke_fd did not wake wait (waited %.0f ms)", ms_since(start))
	testing.expect(t, ipc.poll_set_woken(&set), "poll_set_woken is false after poll_set_poke_fd")
	testing.expect(t, !ipc.poll_set_woken(&set), "poll_set_woken is true twice")
}

@(test)
test_P28_poke_fd_after_clear_is_noop :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	testing.expect_value(t, ipc.poll_set_wake_fd(nil), posix.FD(-1))
	empty: ipc.Poll_Set
	testing.expect_value(t, ipc.poll_set_wake_fd(&empty), posix.FD(-1))

	set: ipc.Poll_Set
	if !expect_ok(t, ipc.poll_set_init(&set, 8), "poll_set_init") do return
	defer ipc.poll_set_destroy(&set)

	wake_fd: posix.FD = ipc.poll_set_wake_fd(&set)
	testing.expect(t, wake_fd >= 0, "open set wake fd must be >= 0")
	// Owner clears the atomic fd before teardown: subsequent pokes are no-ops.
	sync.atomic_store(&wake_fd, posix.FD(-1))
	ipc.poll_set_poke_fd(sync.atomic_load(&wake_fd))

	start := time.tick_now()
	ipc.poll_set_wait(&set, now_ns() + 150_000_000)
	testing.expectf(t, ms_since(start) >= 130, "cleared fd woke the set after %.0f ms", ms_since(start))
	testing.expect(t, !ipc.poll_set_woken(&set), "poll_set_woken is true after poking cleared fd")
}

@(private = "file")
_stress_wake_fd: posix.FD = -1

@(private = "file")
_stress_stop: bool

@(private = "file")
_stress_pokes: i64

@(private = "file")
_on_stress_sigusr1 :: proc "c" (_: posix.Signal) {
	saved := posix.errno()
	fd := sync.atomic_load(&_stress_wake_fd)
	if fd >= 0 {
		ipc.poll_set_poke_fd(fd)
		sync.atomic_add(&_stress_pokes, 1)
	}
	posix.errno(saved)
}

@(private = "file")
_stress_spammer :: proc(owner: posix.pthread_t) {
	// Target the owner thread directly via pthread_kill so signals are only
	// delivered to the thread running the block/clear/restore/unblock teardown
	// (and never to Odin's test-runner threads).
	for !sync.atomic_load(&_stress_stop) {
		posix.pthread_kill(owner, .SIGUSR1)
	}
}

@(test)
test_P28_signal_teardown_stress :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	sync.atomic_store(&_stress_wake_fd, posix.FD(-1))
	sync.atomic_store(&_stress_stop, false)
	sync.atomic_store(&_stress_pokes, 0)

	sig_mask, orig_mask: posix.sigset_t
	posix.sigemptyset(&sig_mask)
	posix.sigaddset(&sig_mask, .SIGUSR1)
	posix.pthread_sigmask(.BLOCK, &sig_mask, &orig_mask)

	// Keep SIGUSR1 ignored while no set is installed so teardown unblocking
	// never terminates the test process with default SIGUSR1 disposition.
	// Deferred restore runs AFTER the sender thread has been stopped and joined.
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

	deadline := time.tick_add(time.tick_now(), 500 * time.Millisecond)
	iters := 0
	stray := 0
	for time.tick_now()._nsec < deadline._nsec {
		set: ipc.Poll_Set
		if !expect_ok(t, ipc.poll_set_init(&set, 8), "poll_set_init") do return
		sync.atomic_store(&_stress_wake_fd, ipc.poll_set_wake_fd(&set))

		act := posix.sigaction_t{sa_handler = _on_stress_sigusr1, sa_flags = {.RESTART}}
		posix.sigemptyset(&act.sa_mask)
		old: posix.sigaction_t
		if !testing.expect(t, posix.sigaction(.SIGUSR1, &act, &old) == .OK, "sigaction install") do return

		// Wait briefly for a live signal poke to wake this set before tearing
		// it down under continued pthread_kill spam (a 20-cycle spin is too
		// short on oversubscribed CI VMs).
		ipc.poll_set_wait(&set, now_ns() + 2_000_000)

		// Contract teardown: block -> clear atomic fd -> restore disposition -> unblock -> destroy
		posix.pthread_sigmask(.BLOCK, &sig_mask, nil)
		sync.atomic_store(&_stress_wake_fd, posix.FD(-1))
		posix.sigaction(.SIGUSR1, &old, nil)
		posix.pthread_sigmask(.UNBLOCK, &sig_mask, nil)
		ipc.poll_set_destroy(&set)

		// Immediately open a sentinel pipe reusing the closed fd numbers and
		// verify no stray byte lands in it from an in-flight handler.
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
