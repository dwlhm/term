package ipc_contract

// P49: a client driven by a loop of the caller's own (client_pollfd, then
// client_poll NO_WAIT): answers come once its fd is ready, NO_WAIT never
// blocks, and a client that waits this way still keeps alive.

import "core:sys/posix"
import "core:testing"
import "core:time"
import ipc "../"
import wait "../../wait"

@(test)
test_P49_a_client_driven_from_an_outside_poll :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o: Owner
	if !owner_open(t, &o, {dir, "s"}, nil, {idle_ms = 300}) do return
	defer owner_close(&o)
	c: ipc.Client
	if !expect_ok(t, ipc.client_open(&c, {dir, "s"}, test_protocol(), {role = TEST_ROLE_CLIENT, keepalive_ms = 100}), "client_open") do return
	defer ipc.client_close(&c)
	start := time.tick_now()
	_, err := ipc.client_poll(&c, ipc.NO_WAIT)
	testing.expectf(t, err.kind == .Timeout && time.tick_since(start) < 50 * time.Millisecond, "NO_WAIT with nothing there: %v after %v", err.kind, time.tick_since(start))
	// one second of only the outside loop: the keepalive goes out at due
	for time.tick_since(start) < time.Second {
		_outside_wait(&c, 50)
		for {
			if _, perr := ipc.client_poll(&c, ipc.NO_WAIT); perr.kind != .None do break
		}
	}
	tk, serr := ipc.client_start(&c, TEST_PING, []u8{9, 0, 0, 0})
	if !expect_ok(t, serr, "client_start after a second of outside waits (still joined)") do return
	got := false
	for i := 0; i < 100 && !got; i += 1 {
		_outside_wait(&c, 50)
		for {
			ev, perr := ipc.client_poll(&c, ipc.NO_WAIT)
			if perr.kind != .None do break
			if a, is := ev.(ipc.Late_Answer); is && a.ticket == tk && a.err.kind == .None do got = true
		}
	}
	testing.expect(t, got, "the answer came through the outside loop")
}

// _outside_wait: what a caller's loop does — poll the client's fd until it
// is ready or due (the caller then drains client_poll NO_WAIT).
@(private = "file")
_outside_wait :: proc(c: ^ipc.Client, ms: int) {
	pfd, due, ok := ipc.client_pollfd(c)
	if !ok do return
	wait := ms
	if due != {} do wait = max(0, min(ms, int(time.tick_diff(time.tick_now(), due) / time.Millisecond)))
	_ = posix.poll(&pfd, 1, i32(wait))
}

@(test)
test_P49_a_client_driven_from_wait_poll_set :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o: Owner
	if !owner_open(t, &o, {dir, "s"}, nil, {idle_ms = 300}) do return
	defer owner_close(&o)
	c: ipc.Client
	if !expect_ok(t, ipc.client_open(&c, {dir, "s"}, test_protocol(), {role = TEST_ROLE_CLIENT, keepalive_ms = 100}), "client_open") do return
	defer ipc.client_close(&c)

	set: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set, 4), wait.Error.None) do return
	defer wait.destroy(&set)
	src, want, _, ok := ipc.client_wait_source(&c)
	if !testing.expect(t, ok && wait.source_valid(src), "client_wait_source on open client") do return
	watch, werr := wait.watch(&set, src, proc(_: rawptr, _: wait.Event, _: wait.Ended_Reason) {}, nil, want)
	if !testing.expect_value(t, werr, wait.Error.None) do return
	defer wait.unwatch(&set, watch)

	start := time.tick_now()
	for time.tick_since(start) < time.Second {
		_, w, due, wok := ipc.client_wait_source(&c)
		if !testing.expect(t, wok, "client_wait_source alive") do return
		wait.set_want(&set, watch, w)
		cap_due := now_ns() + 50_000_000
		wait.wait(&set, min(cap_due, due) if due > 0 else cap_due)
		for {
			if _, perr := ipc.client_poll(&c, ipc.NO_WAIT); perr.kind != .None do break
		}
	}
	tk, serr := ipc.client_start(&c, TEST_PING, []u8{9, 0, 0, 0})
	if !expect_ok(t, serr, "client_start after wait.Poll_Set keepalives") do return
	got := false
	for i := 0; i < 100 && !got; i += 1 {
		_, w, due, wok := ipc.client_wait_source(&c)
		if !wok do break
		wait.set_want(&set, watch, w)
		cap_due := now_ns() + 50_000_000
		wait.wait(&set, min(cap_due, due) if due > 0 else cap_due)
		for {
			ev, perr := ipc.client_poll(&c, ipc.NO_WAIT)
			if perr.kind != .None do break
			if a, is := ev.(ipc.Late_Answer); is && a.ticket == tk && a.err.kind == .None do got = true
		}
	}
	testing.expect(t, got, "the answer came through wait.Poll_Set + client_wait_source")

	// Closing the server delivers Ended on the wait watch and closes the client on client_poll.
	ended := false
	watch2 := watch
	wait.unwatch(&set, watch2)
	watch2, werr = wait.watch(&set, src, proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
		if ev == .Ended do (^bool)(user)^ = true
	}, &ended, {.Readable})
	if !testing.expect_value(t, werr, wait.Error.None) do return
	defer if !ended do wait.unwatch(&set, watch2)

	owner_close(&o)
	wait.wait(&set, now_ns() + 2_000_000_000)
	testing.expect(t, ended, "closing the server must deliver Ended on client_wait_source")
	closed := false
	for _ in 0 ..< 16 {
		_, perr := ipc.client_poll(&c, ipc.NO_WAIT)
		if perr.kind == .Closed {
			closed = true
			break
		}
		if perr.kind == .Timeout do break
	}
	testing.expect(t, closed, "client_poll after Ended must observe .Closed")
}
