package wait_tests

// The rules of Poll_Set that hold on every OS, on the fake driver: order of
// events, stale names, deadlines, wakes, and sources that arm themselves.
// What only a real OS shows is tested with the OS drivers.

import "core:mem"
import "core:testing"
import "core:time"
import wait ".."
import fake "../driver/fake"

@(init)
_register :: proc "contextless" () { fake.register() }

// _Log records what a watch was told: r, w, then e/h/i for Ended (error,
// hangup, invalid) and d for its deadline.
@(private = "file")
_Log :: struct {
	buf:   [32]u8,
	n:     int,
	set:   ^wait.Poll_Set,
	drop:  wait.Watch,  // unwatched from the next callback
	again: wait.Source, // watched again when this one ends
	err:   wait.Error,  // of that
}

@(private = "file")
_add :: proc(l: ^_Log, c: u8) { if l.n < len(l.buf) do l.buf[l.n], l.n = c, l.n + 1 }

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
	case .Readable: _add(l, 'r')
	case .Writable: _add(l, 'w')
	case .Ended:    _add(l, 'i' if reason == .Invalid else 'h' if reason == .Hangup else 'e')
	}
	if l.drop != 0 {
		wait.unwatch(l.set, l.drop)
		l.drop = 0
	}
	if ev == .Ended && wait.source_valid(l.again) {
		_, l.err = wait.watch(l.set, l.again, _on_ready, l)
		l.again = {}
	}
}

@(private = "file")
_on_due :: proc(user: rawptr) { _add((^_Log)(user), 'd') }

@(private = "file")
_open :: proc(t: ^testing.T, set: ^wait.Poll_Set, capacity: int) -> bool {
	return testing.expect_value(t, wait.init(set, capacity), wait.Error.None)
}

@(test)
test_init_refuses_what_it_cannot_open :: proc(t: ^testing.T) {
	testing.expect_value(t, wait.init(nil, 1), wait.Error.Bad_Opts)
	set: wait.Poll_Set
	testing.expect_value(t, wait.init(&set, 0), wait.Error.Bad_Opts)
	testing.expect_value(t, wait.init(&set, wait.POLL_SET_MAX + 1), wait.Error.Bad_Opts)
	fake.fail_open = .System
	testing.expect_value(t, wait.init(&set, 1), wait.Error.System)
	wait.register(nil)
	testing.expect_value(t, wait.init(&set, 1), wait.Error.Unsupported)
	fake.register()
	testing.expect(t, set == {}, "a set that did not open is not closed")
	if !_open(t, &set, 1) do return
	testing.expect_value(t, wait.init(&set, 1), wait.Error.Bad_Opts)
	wait.destroy(&set)
	wait.destroy(&set)
}

@(test)
test_a_closed_set_does_nothing :: proc(t: ^testing.T) {
	set: wait.Poll_Set
	h: fake.Handle
	l: _Log
	_, err := wait.watch(&set, fake.handle_source(&h), _on_ready, &l)
	testing.expect_value(t, err, wait.Error.Closed)
	wait.wait(&set, -1)
	wait.poke(&set)
	wait.unwatch(&set, 1)
	wait.wake_signal({})
	testing.expect(t, !wait.woken(&set) && wait.wake_token(&set) == {}, "a closed set woke")
}

@(test)
test_watch_refuses_what_it_cannot_serve :: proc(t: ^testing.T) {
	set: wait.Poll_Set
	if !_open(t, &set, 2) do return
	defer wait.destroy(&set)
	h1, h2, h3: fake.Handle
	l: _Log
	nothing, half, both: wait.Source_Ops
	half.arm = proc(raw: uintptr, waker: wait.Wake_Token, want: wait.Want) -> (r: wait.Want, e: wait.Ended_Reason, err: wait.Error) { return }
	both = {
		os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw },
		arm       = half.arm,
		disarm    = proc(raw: uintptr) {},
	}
	refused := [?]wait.Source{{}, wait.source_make(&nothing, 1), wait.source_make(&half, 1), wait.source_make(&both, 1)}
	for src in refused {
		_, err := wait.watch(&set, src, _on_ready, &l)
		testing.expect_value(t, err, wait.Error.Bad_Opts)
	}
	_, err := wait.watch(&set, fake.handle_source(&h1), nil, &l)
	testing.expect_value(t, err, wait.Error.Bad_Opts)
	_, err = wait.watch(&set, fake.handle_source(&h1), _on_ready, &l, due_ns = 1)
	testing.expect_value(t, err, wait.Error.Bad_Opts)
	_, err = wait.watch(&set, fake.handle_source(&h1), _on_ready, &l)
	testing.expect_value(t, err, wait.Error.None)
	// Duplicate active OS handle in the same set is refused.
	_, err = wait.watch(&set, fake.handle_source(&h1), _on_ready, &l)
	testing.expect_value(t, err, wait.Error.Bad_Opts)
	_, err = wait.watch(&set, fake.handle_source(&h2), _on_ready, &l)
	testing.expect_value(t, err, wait.Error.None)
	_, err = wait.watch(&set, fake.handle_source(&h3), _on_ready, &l)
	testing.expect_value(t, err, wait.Error.Busy)
}

@(test)
test_events_come_in_order_and_ended_is_last :: proc(t: ^testing.T) {
	Case :: struct {
		has:  fake.Handle,
		want: wait.Want,
		told: string,
	}
	cases := [?]Case{
		{{{.Readable, .Writable}, .None}, {.Readable, .Writable}, "rw"},
		{{{.Readable, .Writable}, .None}, {.Writable}, "w"},
		{{{.Readable, .Writable}, .None}, {}, ""},
		{{{.Readable}, .Hangup}, {.Ended}, ""}, // Ended asks for nothing
		{{{.Readable, .Writable}, .Hangup}, {.Readable, .Writable}, "rh"},
		{{{.Readable}, .Error}, {.Readable}, "re"},
		{{{.Readable, .Writable}, .Invalid}, {.Readable, .Writable}, "i"},
	}
	for c in cases {
		set: wait.Poll_Set
		if !_open(t, &set, 1) do return
		defer wait.destroy(&set)
		h := c.has
		l: _Log
		wait.watch(&set, fake.handle_source(&h), _on_ready, &l, c.want)
		wait.wait(&set, -1)
		testing.expectf(t, string(l.buf[:l.n]) == c.told, "%v: told %q", c, string(l.buf[:l.n]))
		if c.has.ended == .None || l.n == 0 do continue
		_told(&l)
		wait.wait(&set, -1)
		testing.expectf(t, l.n == 0, "%v: told %q after it ended", c, string(l.buf[:l.n]))
	}
}

@(test)
test_an_ended_watch_can_be_watched_again_at_once :: proc(t: ^testing.T) {
	set: wait.Poll_Set
	if !_open(t, &set, 1) do return // the slot must be free before Ended
	defer wait.destroy(&set)
	h := fake.Handle{{.Readable}, .Hangup}
	l := _Log{set = &set, again = fake.handle_source(&h)}
	wait.watch(&set, l.again, _on_ready, &l)
	wait.wait(&set, -1)
	testing.expect_value(t, l.err, wait.Error.None)
	wait.wait(&set, -1)
	testing.expect_value(t, _told(&l), "rhrh")
}

@(test)
test_a_watch_dropped_in_a_callback_hears_nothing_more :: proc(t: ^testing.T) {
	set: wait.Poll_Set
	if !_open(t, &set, 2) do return
	defer wait.destroy(&set)
	a, b := fake.Handle{{.Readable}, .Hangup}, fake.Handle{{.Readable}, .Hangup}
	la, lb := _Log{set = &set}, _Log{set = &set}
	wa, _ := wait.watch(&set, fake.handle_source(&a), _on_ready, &la)
	la.drop = wa // itself: no Ended after Readable
	wait.watch(&set, fake.handle_source(&b), _on_ready, &lb)
	wait.wait(&set, -1)
	testing.expect_value(t, _told(&la), "r")
	testing.expect_value(t, _told(&lb), "rh")

	wa, _ = wait.watch(&set, fake.handle_source(&a), _on_ready, &la)
	la.drop, _ = wait.watch(&set, fake.handle_source(&b), _on_ready, &lb)
	wait.wait(&set, -1) // the other one, ready in the same round
	testing.expect_value(t, _told(&lb), "")
}

@(test)
test_a_slot_reused_in_a_round_gets_no_event_of_the_old_watch :: proc(t: ^testing.T) {
	Swap :: struct {
		set:    wait.Poll_Set,
		old:    wait.Watch,
		quiet:  fake.Handle,
		l:      _Log,
		err:    wait.Error,
	}
	x: Swap
	if !_open(t, &x.set, 2) do return
	defer wait.destroy(&x.set)
	a, b := fake.Handle{ready = {.Readable}}, fake.Handle{ready = {.Readable}}
	wait.watch(&x.set, fake.handle_source(&a), proc(user: rawptr, _: wait.Event, _: wait.Ended_Reason) {
		x := (^Swap)(user)
		if x.old == 0 do return
		wait.unwatch(&x.set, x.old)
		x.old = 0
		_, x.err = wait.watch(&x.set, fake.handle_source(&x.quiet), _on_ready, &x.l)
	}, &x)
	x.old, _ = wait.watch(&x.set, fake.handle_source(&b), _on_ready, &x.l)
	wait.wait(&x.set, -1)
	testing.expect_value(t, x.err, wait.Error.None)
	testing.expect_value(t, x.l.n, 0)
}

@(test)
test_a_stale_name_touches_nobody :: proc(t: ^testing.T) {
	set: wait.Poll_Set
	if !_open(t, &set, 1) do return
	defer wait.destroy(&set)
	h := fake.Handle{ready = {.Readable}}
	l: _Log
	old, _ := wait.watch(&set, fake.handle_source(&h), _on_ready, &l)
	wait.unwatch(&set, old)
	new_, _ := wait.watch(&set, fake.handle_source(&h), _on_ready, &l, on_due = _on_due)
	testing.expect(t, old != 0 && new_ != 0 && old != new_, "two watches with one name")
	wait.set_want(&set, old, {})
	wait.set_due(&set, old, 1)
	wait.unwatch(&set, old)
	wait.wait(&set, -1)
	testing.expect_value(t, _told(&l), "r")
}

@(test)
test_deadlines :: proc(t: ^testing.T) {
	set: wait.Poll_Set
	if !_open(t, &set, 2) do return
	defer wait.destroy(&set)
	a, b: fake.Handle
	l, plain: _Log
	MS :: i64(1_000_000)
	now := time.tick_now()._nsec
	w, _ := wait.watch(&set, fake.handle_source(&a), _on_ready, &l, {}, now, _on_due) // paused, already due
	p, _ := wait.watch(&set, fake.handle_source(&b), _on_ready, &plain)
	wait.wait(&set, -1)
	testing.expect_value(t, fake.state(&set).timeout_ms, 0)
	testing.expect_value(t, _told(&l), "d")
	wait.wait(&set, -1) // once, and the watch stays
	testing.expect_value(t, fake.state(&set).timeout_ms, -1)
	testing.expect_value(t, _told(&l), "")

	// The nearest of the caller's and the watches' is the timeout, rounded up.
	now = time.tick_now()._nsec
	wait.set_due(&set, w, now + 60_000 * MS)
	wait.wait(&set, now + 90_000 * MS)
	ms := fake.state(&set).timeout_ms
	testing.expectf(t, ms > 50_000 && ms <= 60_000, "timeout %d ms for a deadline 60000 ms away", ms)
	wait.wait(&set, now + 30_000 * MS)
	ms = fake.state(&set).timeout_ms
	testing.expectf(t, ms > 20_000 && ms <= 30_000, "timeout %d ms for a caller's 30000 ms", ms)
	wait.wait(&set, max(i64)) // does not overflow
	wait.set_due(&set, w, 0)
	wait.wait(&set, time.tick_now()._nsec + max(i64) / 4)
	testing.expect_value(t, fake.state(&set).timeout_ms, max(i32))
	wait.set_due(&set, p, 1) // has no on_due: no deadline to move
	wait.wait(&set, -1)
	testing.expect_value(t, fake.state(&set).timeout_ms, -1)
	testing.expect(t, l.n == 0 && plain.n == 0, "a deadline that is not due ran")
}

@(test)
test_wakes_count_once :: proc(t: ^testing.T) {
	set: wait.Poll_Set
	if !_open(t, &set, 1) do return
	defer wait.destroy(&set)
	wait.poke(&set)
	wait.wake_signal(wait.wake_token(&set))
	testing.expect(t, !wait.woken(&set), "woken before the wait")
	wait.wait(&set, -1)
	wait.wait(&set, -1) // a wake nobody asked about yet is kept
	testing.expect(t, wait.woken(&set), "the wake was lost")
	testing.expect(t, !wait.woken(&set), "one wake counted twice")
}

@(test)
test_a_source_that_is_ready_when_armed_does_not_sleep :: proc(t: ^testing.T) {
	set: wait.Poll_Set
	if !_open(t, &set, 2) do return
	defer wait.destroy(&set)
	a := fake.Armed{has = {ready = {.Readable, .Writable}}}
	h := fake.Handle{ready = {.Readable}}
	l, lh: _Log
	w, _ := wait.watch(&set, fake.armed_source(&a), _on_ready, &l)
	wait.watch(&set, fake.handle_source(&h), _on_ready, &lh)
	wait.wait(&set, -1)
	testing.expect_value(t, fake.state(&set).timeout_ms, 0)
	testing.expect_value(t, _told(&l), "r") // writable too, but that was not asked
	testing.expect_value(t, _told(&lh), "r") // the others still get their turn
	wait.set_want(&set, w, {.Writable})
	a.ready = {.Readable} // has only what nobody wants: that is no reason to spin
	wait.wait(&set, -1)
	testing.expect_value(t, fake.state(&set).timeout_ms, -1)
	testing.expect_value(t, _told(&l), "")
	testing.expect_value(t, a.disarms, 0)
}

@(test)
test_a_source_that_gets_ready_during_the_sleep_is_told_this_round :: proc(t: ^testing.T) {
	set: wait.Poll_Set
	if !_open(t, &set, 1) do return
	defer wait.destroy(&set)
	a: fake.Armed
	l: _Log
	wait.watch(&set, fake.armed_source(&a), _on_ready, &l)
	s := fake.state(&set)
	s.data = &a
	s.during = proc(data: rawptr) {
		a := (^fake.Armed)(data)
		a.ready, a.ended = {.Readable}, .Hangup
		wait.wake_signal(a.waker)
	}
	wait.wait(&set, -1)
	testing.expect_value(t, s.timeout_ms, -1)
	testing.expect_value(t, _told(&l), "rh")
	testing.expect(t, a.disarms == 1 && a.waker == {}, "an ended source still has the set's waker")
}

@(test)
test_a_source_is_disarmed_however_its_watch_goes :: proc(t: ^testing.T) {
	set: wait.Poll_Set
	if !_open(t, &set, 3) do return
	a: [3]fake.Armed
	a[0].err = .System // cannot be armed: it ended
	l: [3]_Log
	w: [3]wait.Watch
	for &x, i in a do w[i], _ = wait.watch(&set, fake.armed_source(&x), _on_ready, &l[i])
	wait.wait(&set, -1)
	testing.expect_value(t, _told(&l[0]), "e")
	wait.unwatch(&set, w[1])
	wait.unwatch(&set, w[1])
	wait.destroy(&set)
	for x, i in a do testing.expectf(t, x.disarms == 1 && x.waker == {}, "source %d: %d disarms, waker %v", i, x.disarms, x.waker)
}

@(test)
test_a_round_allocates_nothing_and_destroy_frees_all :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	set: wait.Poll_Set
	if !_open(t, &set, 8) do return
	h := fake.Handle{ready = {.Readable}}
	a := fake.Armed{has = {ready = {.Readable}}}
	l: _Log
	before := track.total_allocation_count
	for _ in 0 ..< 100 {
		x, _ := wait.watch(&set, fake.handle_source(&h), _on_ready, &l)
		y, _ := wait.watch(&set, fake.armed_source(&a), _on_ready, &l)
		wait.wait(&set, 0)
		wait.unwatch(&set, x)
		wait.unwatch(&set, y)
	}
	testing.expect_value(t, track.total_allocation_count, before)
	wait.destroy(&set)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
