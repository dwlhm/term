package feature_holder_tests

import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:time"
import proto "../../../../packages/session_wire"
import codec "../../../../packages/ipc/codec"
import pty "../../../../packages/pty"

@(test)
test_output_before_exit :: proc(t: ^testing.T) {
	f := fixture_start()
	c := client_connect(f.path)
	client_spawn(c, 1, {"/bin/sh", "-c", "printf hi; exit 3"})
	testing.expect(t, client_wait_kind(c, proto.MSG_SPAWNED, 1, 3000) >= 0, "SPAWNED")
	i := client_wait_kind(c, proto.MSG_EXITED, 1, 3000)
	testing.expect(t, i >= 0, "EXITED")
	if i >= 0 {
		testing.expect_value(t, client_output(c, 1, i), "hi")
		r := codec.wire_reader(c.log[i].data)
		e := proto.dec_exit(&r)
		testing.expect_value(t, e.code, 3)
		testing.expect(t, !e.signaled, "exited normally")
	}
	// SPAWN of a known id answers SPAWNED again (idempotent).
	client_spawn(c, 1, {"/bin/sh", "-c", "exit 0"})
	testing.expect(t, wait_count(c, proto.MSG_SPAWNED, 1, 2), "second SPAWNED")
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}

@(test)
test_reconnect_gets_welcome_and_tail :: proc(t: ^testing.T) {
	f := fixture_start()
	a := client_connect(f.path)
	client_spawn(a, 7, {"/bin/sh", "-c", "printf early; sleep 30"})
	testing.expect(t, client_wait_output(a, 7, "early", 3000), "first output")
	client_close(a) // drop without GOODBYE: a crash for the next core

	b := client_connect(f.path)
	wi := client_wait_kind(b, proto.MSG_WELCOME, 0, 3000)
	testing.expect(t, wi >= 0, "WELCOME")
	if wi >= 0 {
		r := codec.wire_reader(b.log[wi].data)
		w := proto.dec_welcome(&r)
		testing.expect_value(t, w.previous, u8(2))
		testing.expect_value(t, w.count, u32(1))
		held := proto.dec_held(&r)
		testing.expect(t, codec.wr_done(&r), "WELCOME decodes")
		testing.expect_value(t, held.id, u32(7))
		testing.expect(t, held.pid > 0 && !held.exited, "held session alive")
	}
	ti := client_wait_kind(b, proto.MSG_TAIL, 7, 3000)
	testing.expect(t, ti >= 0 && string(b.log[ti].data) == "early", "TAIL holds earlier output")
	client_close(b)
	testing.expect_value(t, fixture_stop(f), 0)
}

@(test)
test_resize_seen_by_stty :: proc(t: ^testing.T) {
	f := fixture_start()
	c := client_connect(f.path)
	client_spawn(c, 2, {"/bin/sh", "-c", "read line; stty size"})
	testing.expect(t, client_wait_kind(c, proto.MSG_SPAWNED, 2, 3000) >= 0, "SPAWNED")
	buf: [16]u8
	w := codec.wire_writer(buf[:])
	proto.enc_size(&w, {cols = 100, rows = 40, xpixel = 800, ypixel = 640})
	client_send(c, proto.MSG_RESIZE, 2, codec.wire_bytes_written(&w))
	client_send(c, proto.MSG_INPUT, 2, transmute([]u8)string("go\n"))
	i := client_wait_kind(c, proto.MSG_EXITED, 2, 3000)
	testing.expect(t, i >= 0, "EXITED")
	testing.expect(t, contains(client_output(c, 2), "40 100"), "stty size sees the new size")
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}

// A signal goes where ^C goes: the foreground group, not only the child. The
// shell traps INT and waits for sleep; signalling the shell alone would leave
// sleep running for 30 s, so AFTER would never show in time.
@(test)
test_signal_reaches_foreground_group :: proc(t: ^testing.T) {
	f := fixture_start()
	c := client_connect(f.path)
	client_spawn(c, 4, {"/bin/sh", "-c", "trap 'echo TRAPPED' INT; echo READY; /bin/sleep 30; echo AFTER"})
	testing.expect(t, client_wait_kind(c, proto.MSG_SPAWNED, 4, 3000) >= 0, "SPAWNED")
	for _ in 0..<60 {
		if contains(client_output(c, 4), "READY") do break
		client_pump(c, 50)
	}
	time.sleep(100 * time.Millisecond) // sleep is exec'd
	client_signal(c, 4, .SIGINT)
	testing.expect(t, client_wait_kind(c, proto.MSG_EXITED, 4, 3000) >= 0, "EXITED soon after SIGINT")
	testing.expectf(t, contains(client_output(c, 4), "AFTER"), "sleep got INT: %q", client_output(c, 4))
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}

@(test)
test_signal_term :: proc(t: ^testing.T) {
	f := fixture_start()
	c := client_connect(f.path)
	client_spawn(c, 3, {"/bin/sleep", "30"})
	testing.expect(t, client_wait_kind(c, proto.MSG_SPAWNED, 3, 3000) >= 0, "SPAWNED")
	client_signal(c, 3, .SIGTERM)
	i := client_wait_kind(c, proto.MSG_EXITED, 3, 3000)
	testing.expect(t, i >= 0, "EXITED after SIGTERM")
	if i >= 0 {
		r := codec.wire_reader(c.log[i].data)
		e := proto.dec_exit(&r)
		testing.expect(t, e.signaled && e.signal == i32(posix.Signal.SIGTERM), "killed by SIGTERM")
	}
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}

@(test)
test_release_with_background_grandchild :: proc(t: ^testing.T) {
	f := fixture_start()
	c := client_connect(f.path)
	client_spawn(c, 4, {"/bin/sh", "-c", "sleep 30 & echo bg=$!; wait"})
	testing.expect(t, client_wait_output(c, 4, "\n", 3000), "grandchild pid printed")
	out := client_output(c, 4)
	gpid := 0
	if k := strings.index(out, "bg="); k >= 0 {
		for ch in out[k + 3:] {
			if ch < '0' || ch > '9' do break
			gpid = gpid * 10 + int(ch - '0')
		}
	}
	testing.expect(t, gpid > 0, "grandchild pid parsed")
	start := time.tick_now()
	client_send(c, proto.MSG_RELEASE, 4)
	// The holder must answer at once: a new spawn is served right after.
	client_spawn(c, 5, {"/bin/sh", "-c", "exit 0"})
	testing.expect(t, client_wait_kind(c, proto.MSG_SPAWNED, 5, 2000) >= 0, "holder responsive after RELEASE")
	testing.expect(t, time.tick_since(start) < 2 * time.Second, "RELEASE does not hang")
	gone := false
	for _ in 0..<100 {
		if posix.kill(posix.pid_t(gpid), posix.Signal(0)) != .OK {
			gone = true
			break
		}
		time.sleep(20 * time.Millisecond)
	}
	testing.expect(t, gone, "grandchild holding the tty was hung up")
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}

@(test)
test_newest_hello_wins :: proc(t: ^testing.T) {
	f := fixture_start()
	a := client_connect(f.path)
	client_spawn(a, 9, {"/bin/sleep", "30"})
	testing.expect(t, client_wait_kind(a, proto.MSG_SPAWNED, 9, 3000) >= 0, "SPAWNED")
	b := client_connect(f.path)
	testing.expect(t, client_wait_kind(b, proto.MSG_WELCOME, 0, 3000) >= 0, "new core welcomed")
	for _ in 0..<40 do if !a.closed do client_pump(a, 50)
	testing.expect(t, a.closed, "older core link closed")
	client_close(a)
	client_close(b)
	testing.expect_value(t, fixture_stop(f), 0)
}

@(test)
test_shutdown_ends_everything :: proc(t: ^testing.T) {
	f := fixture_start()
	c := client_connect(f.path)
	client_spawn(c, 1, {"/bin/sleep", "30"})
	si := client_wait_kind(c, proto.MSG_SPAWNED, 1, 3000)
	testing.expect(t, si >= 0, "SPAWNED")
	pid := rec_u32(c.log[si]) if si >= 0 else 0
	client_goodbye(c, .Shutdown)
	testing.expect(t, client_wait_kind(c, proto.MSG_BYE, 0, 3000) >= 0, "BYE")
	code := fixture_stop(f)
	testing.expect_value(t, code, 0)
	testing.expect(t, pid > 0 && posix.kill(posix.pid_t(pid), posix.Signal(0)) != .OK, "session process gone")
	client_close(c)
}

@(test)
test_handover_clears_tails :: proc(t: ^testing.T) {
	f := fixture_start()
	a := client_connect(f.path)
	client_spawn(a, 6, {"/bin/sh", "-c", "printf before; sleep 30"})
	testing.expect(t, client_wait_output(a, 6, "before", 3000), "output")
	client_goodbye(a, .Handover)
	testing.expect(t, client_wait_kind(a, proto.MSG_BYE, 0, 3000) >= 0, "BYE on handover")
	client_close(a)
	b := client_connect(f.path)
	wi := client_wait_kind(b, proto.MSG_WELCOME, 0, 3000)
	if wi >= 0 {
		r := codec.wire_reader(b.log[wi].data)
		testing.expect_value(t, proto.dec_welcome(&r).previous, u8(1))
	}
	ti := client_wait_kind(b, proto.MSG_TAIL, 6, 3000)
	testing.expect(t, ti >= 0 && len(b.log[ti].data) == 0, "tail cleared by handover")
	client_close(b)
	testing.expect_value(t, fixture_stop(f), 0)
}

@(test)
test_welcome_carries_original_started_unix :: proc(t: ^testing.T) {
	f := fixture_start()
	a := client_connect(f.path)
	t0 := time.to_unix_seconds(time.now())
	client_spawn(a, 9, {"/bin/sh", "-c", "sleep 30"})
	si := client_wait_kind(a, proto.MSG_SPAWNED, 9, 3000)
	testing.expect(t, si >= 0, "SPAWNED")
	r_sp := codec.wire_reader(a.log[si].data)
	pid := codec.wr_u32(&r_sp)
	spawn_started := i64(codec.wr_u64(&r_sp))
	testing.expect(t, codec.wr_done(&r_sp), "SPAWNED decoded")
	testing.expect(t, spawn_started >= t0, "spawn_started >= t0")

	time.sleep(1200 * time.Millisecond)
	client_close(a)

	b := client_connect(f.path)
	wi := client_wait_kind(b, proto.MSG_WELCOME, 0, 3000)
	testing.expect(t, wi >= 0, "WELCOME")
	if wi >= 0 {
		r_wel := codec.wire_reader(b.log[wi].data)
		_ = proto.dec_welcome(&r_wel)
		held := proto.dec_held(&r_wel)
		testing.expect(t, codec.wr_done(&r_wel), "WELCOME decodes")
		testing.expect_value(t, held.id, u32(9))
		testing.expect_value(t, held.pid, pid)
		testing.expect_value(t, held.started_unix, spawn_started)
		now_unix := time.to_unix_seconds(time.now())
		testing.expect(t, held.started_unix < now_unix, "started_unix is the original spawn time, not now")
	}
	client_close(b)
	testing.expect_value(t, fixture_stop(f), 0)
}

wait_count :: proc(c: ^Client, kind: u8, channel: u32, want: int) -> bool {
	for _ in 0..<60 {
		n := 0
		for r in c.log do if r.kind == kind && r.channel == channel do n += 1
		if n >= want do return true
		client_pump(c, 50)
	}
	return false
}

@(private = "file")
_spy_prev: ^pty.Driver
@(private = "file")
_spy_reap_calls: int
@(private = "file")
_spy_close_or_hangup_calls: int
@(private = "file")
_spy_hangup_valid_child: bool
@(private = "file")
_spy_signal_valid_child: bool

// Reproduces the _session_forget reaped-PID bug: initial child exits and is
// reaped while a SIGHUP-ignoring background descendant outlives the session
// leader (on Linux the descendant still holds the slave PTY open -> !eof and
// tcgetpgrp is cleared by disassociate_ctty; on macOS XNU revokes the tty ->
// eof). Releasing or signalling after reap must never signal the reaped PID.
@(test)
test_release_after_reap_never_signals_reaped_child :: proc(t: ^testing.T) {
	spy: pty.Driver
	prev := pty.register_for_test(nil)
	testing.expect(t, prev != nil, "host pty driver registered")
	if prev == nil do return
	spy = prev^
	_spy_prev = prev
	sync.atomic_store(&_spy_reap_calls, 0)
	sync.atomic_store(&_spy_close_or_hangup_calls, 0)
	sync.atomic_store(&_spy_hangup_valid_child, false)
	sync.atomic_store(&_spy_signal_valid_child, false)
	spy.try_reap = proc(child: ^pty.Child) -> (pty.Exit_Status, bool, bool) {
		st, reaped, gone := _spy_prev.try_reap(child)
		if reaped || gone do sync.atomic_add(&_spy_reap_calls, 1)
		return st, reaped, gone
	}
	spy.close = proc(p: ^pty.Pty) {
		sync.atomic_add(&_spy_close_or_hangup_calls, 1)
		_spy_prev.close(p)
	}
	spy.hangup = proc(p: ^pty.Pty, child: ^pty.Child) {
		sync.atomic_add(&_spy_close_or_hangup_calls, 1)
		if child != nil && pty.child_valid(child^) {
			sync.atomic_store(&_spy_hangup_valid_child, true)
		}
		_spy_prev.hangup(p, child)
	}
	spy.signal_raw = proc(p: pty.Pty, child: ^pty.Child, raw_sig: i32) -> (bool, bool) {
		if child != nil && pty.child_valid(child^) {
			sync.atomic_store(&_spy_signal_valid_child, true)
		}
		return _spy_prev.signal_raw(p, child, raw_sig)
	}
	pty.register_for_test(&spy)
	defer {
		pty.register_for_test(prev)
		_spy_prev = nil
	}

	f := fixture_start()
	c := client_connect(f.path)
	// Child ignores SIGHUP before forking sleep so the grandchild inherits
	// SIG_IGN for SIGHUP and survives session-leader exit.
	client_spawn(c, 4, {"/bin/sh", "-c", "trap '' HUP; /bin/sleep 30 & echo bg=$!; exit 0"})
	testing.expect(t, client_wait_output(c, 4, "\n", 3000), "grandchild pid printed")
	out := client_output(c, 4)
	gpid := 0
	if k := strings.index(out, "bg="); k >= 0 {
		for ch in out[k + 3:] {
			if ch < '0' || ch > '9' do break
			gpid = gpid * 10 + int(ch - '0')
		}
	}
	testing.expect(t, gpid > 0, "grandchild pid parsed")
	defer if gpid > 0 do posix.kill(posix.pid_t(gpid), .SIGKILL)

	// Wait until the initial shell is reaped and EXITED is reported.
	testing.expect(t, client_wait_kind(c, proto.MSG_EXITED, 4, 3000) >= 0, "initial child reaped and EXITED")
	testing.expect(t, posix.kill(posix.pid_t(gpid), posix.Signal(0)) == .OK, "SIGHUP-ignoring grandchild survived shell exit")

	// Signal and release after reap must never touch the reaped child PID.
	client_signal(c, 4, .SIGTERM)
	client_send(c, proto.MSG_RELEASE, 4)
	client_spawn(c, 5, {"/bin/sh", "-c", "exit 0"})
	testing.expect(t, client_wait_kind(c, proto.MSG_SPAWNED, 5, 2000) >= 0, "holder responsive after RELEASE")

	testing.expect(t, sync.atomic_load(&_spy_reap_calls) >= 1, "child reaped via pty.try_reap")
	testing.expect(t, sync.atomic_load(&_spy_close_or_hangup_calls) >= 1, "release closed/hung up via pty driver")
	testing.expect(t, !sync.atomic_load(&_spy_hangup_valid_child), "hangup must not receive a valid/reaped child")
	testing.expect(t, !sync.atomic_load(&_spy_signal_valid_child), "signal must not target a reaped child")

	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}
