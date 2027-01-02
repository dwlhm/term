#+build windows
package wait_host_tests

// Real-OS contract tests for packages/wait on Windows (driver/windows).

import "core:fmt"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import wait "../../.."
import host ".."
import wait_win "../../windows"

@(init)
_register_host :: proc "contextless" () {
	host.register()
}

@(private = "file")
_now_ns :: proc() -> i64 {
	return time.tick_now()._nsec
}

@(private = "file")
_ms_since :: proc(t0: time.Tick) -> f64 {
	return f64(time.tick_since(t0)) / f64(time.Millisecond)
}

@(test)
test_windows_timer_deadline_and_poke :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set, 8), wait.Error.None) do return
	defer wait.destroy(&set)

	// Deadline sleep respects timeout.
	t0 := time.tick_now()
	wait.wait(&set, _now_ns() + 40_000_000)
	took := _ms_since(t0)
	testing.expectf(t, took >= 25 && took < 1000, "deadline sleep took %.0f ms", took)
	testing.expect(t, !wait.woken(&set), "timeout should not set woken")

	// Cross-thread poke wakes wait promptly.
	th := thread.create_and_start_with_poly_data(&set, proc(s: ^wait.Poll_Set) {
		time.sleep(30 * time.Millisecond)
		wait.poke(s)
	})
	defer {
		thread.join(th)
		thread.destroy(th)
	}
	t1 := time.tick_now()
	wait.wait(&set, _now_ns() + 5_000_000_000)
	poke_ms := _ms_since(t1)
	testing.expectf(t, poke_ms >= 15 && poke_ms < 1000, "poke woke wait after %.0f ms", poke_ms)
	testing.expect(t, wait.woken(&set), "woken true once after poke")
	testing.expect(t, !wait.woken(&set), "woken cleared after read")
}

@(test)
test_windows_destroy_waits_for_concurrent_wake_signal :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	// Stress: another thread hammers wake_signal(tok) while sets are repeatedly
	// created and destroyed. Generation check + refcount must prevent UAF or
	// signalling a closed/reused handle.
	Ctx :: struct {
		tok:  uintptr, // atomic
		stop: bool,    // atomic
	}
	ctx := new(Ctx)
	defer free(ctx)
	th := thread.create_and_start_with_poly_data(ctx, proc(c: ^Ctx) {
		for !sync.atomic_load(&c.stop) {
			raw := sync.atomic_load(&c.tok)
			if raw != 0 do wait.wake_signal({_raw = raw})
		}
	})
	defer {
		sync.atomic_store(&ctx.stop, true)
		thread.join(th)
		thread.destroy(th)
	}

	for _ in 0 ..< 100 {
		set: wait.Poll_Set
		if !testing.expect_value(t, wait.init(&set, 4), wait.Error.None) do break
		tok := wait.wake_token(&set)
		sync.atomic_store(&ctx.tok, tok._raw)
		wait.wait(&set, _now_ns() + 5_000_000)
		wait.destroy(&set)
	}
	sync.atomic_store(&ctx.tok, 0)
}

@(test)
test_windows_zero_alloc_steady_state :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	set: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set, 8), wait.Error.None) do return
	before := track.total_allocation_count
	for _ in 0 ..< 50 {
		wait.poke(&set)
		wait.wait(&set, 0)
		_ = wait.woken(&set)
	}
	testing.expect_value(t, track.total_allocation_count, before)
	wait.destroy(&set)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_windows_pipe_read_write_eof_and_throughput :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	a, b, err := wait_win.pipe_pair()
	if !testing.expect_value(t, err, wait.Error.None) do return
	defer {
		wait_win.pipe_close(a)
		free(a)
		wait_win.pipe_close(b)
		free(b)
	}

	set: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set, 8), wait.Error.None) do return
	defer wait.destroy(&set)

	Flag :: struct {
		readable: bool,
		ended:    bool,
	}
	f: Flag
	w, werr := wait.watch(&set, wait_win.pipe_source(a), proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
		fl := (^Flag)(user)
		if ev == .Readable do fl.readable = true
		if ev == .Ended do fl.ended = true
	}, &f, {.Readable})
	if !testing.expect_value(t, werr, wait.Error.None) do return

	// Round-trip small message.
	wn, wwb, werr2 := wait_win.pipe_write(b, transmute([]u8)string("hello-win"))
	testing.expect(t, wn == 9 && !wwb && werr2 == .None, "pipe_write")
	wait.wait(&set, _now_ns() + 2_000_000_000)
	testing.expect(t, f.readable, "pipe readable fired")
	buf: [64]u8
	rn, reof, rwb, rerr := wait_win.pipe_read(a, buf[:])
	testing.expect(t, rn == 9 && !reof && !rwb && rerr == .None && string(buf[:rn]) == "hello-win", "pipe_read")

	// Throughput probe (Slice 5c): 8 MiB across overlapped pipe + Poll_Set.
	TOTAL :: 8 << 20
	Writer :: struct {
		p: ^wait_win.Pipe,
	}
	wr := Writer{p = b}
	t0 := time.tick_now()
	th := thread.create_and_start_with_poly_data(&wr, proc(ctx: ^Writer) {
		chunk: [wait_win.PIPE_BUF_SIZE]u8
		sent := 0
		for sent < TOTAL {
			want := min(len(chunk), TOTAL - sent)
			n, wb, we := wait_win.pipe_write(ctx.p, chunk[:want])
			if we != .None do return
			if wb {
				time.sleep(time.Millisecond)
				continue
			}
			sent += n
		}
	})
	got := 0
	rbuf: [wait_win.PIPE_BUF_SIZE]u8
	for got < TOTAL {
		f.readable = false
		wait.wait(&set, _now_ns() + 5_000_000_000)
		for {
			n, eof, wb, re := wait_win.pipe_read(a, rbuf[:])
			if n > 0 {
				got += n
				continue
			}
			if wb || eof || re != .None do break
		}
		if f.ended do break
	}
	thread.join(th)
	thread.destroy(th)
	elapsed_s := f64(time.tick_since(t0)) / f64(time.Second)
	mb_s := (f64(got) / (1024.0 * 1024.0)) / max(elapsed_s, 0.0001)
	fmt.printf("windows pipe throughput: %.1f MB/s (%d bytes in %.3fs)\n", mb_s, got, elapsed_s)
	testing.expect_value(t, got, TOTAL)

	// Closing peer delivers Ended (.Hangup) and EOF on read.
	wait_win.pipe_close(b)
	f.ended = false
	for _ in 0 ..< 10 {
		if f.ended do break
		wait.wait(&set, _now_ns() + 500_000_000)
	}
	testing.expect(t, f.ended, "peer close delivers Ended")
	wait.unwatch(&set, w)
}

@(test)
test_windows_pipe_unwatch_preserves_bytes_and_close_while_pending :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)

	// Part 1 (5d): unwatch does not cancel pending read; moving to a second
	// Poll_Set delivers the arriving bytes without loss.
	a, b, err := wait_win.pipe_pair()
	if !testing.expect_value(t, err, wait.Error.None) do return
	defer {
		wait_win.pipe_close(a)
		free(a)
		wait_win.pipe_close(b)
		free(b)
	}

	set1, set2: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set1, 4), wait.Error.None) do return
	defer wait.destroy(&set1)
	if !testing.expect_value(t, wait.init(&set2, 4), wait.Error.None) do return
	defer wait.destroy(&set2)

	ready1 := false
	w1, werr1 := wait.watch(&set1, wait_win.pipe_source(a), proc(u: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
		if ev == .Readable do (^bool)(u)^ = true
	}, &ready1, {.Readable})
	if !testing.expect_value(t, werr1, wait.Error.None) do return
	// Arm pending read on set1, then unwatch before data arrives.
	wait.wait(&set1, _now_ns() + 5_000_000)
	wait.unwatch(&set1, w1)

	_, _, _ = wait_win.pipe_write(b, transmute([]u8)string("kept-bytes"))
	time.sleep(20 * time.Millisecond)

	ready2 := false
	_, werr2 := wait.watch(&set2, wait_win.pipe_source(a), proc(u: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
		if ev == .Readable do (^bool)(u)^ = true
	}, &ready2, {.Readable})
	if !testing.expect_value(t, werr2, wait.Error.None) do return
	wait.wait(&set2, _now_ns() + 1_000_000_000)
	testing.expect(t, ready2, "second Poll_Set receives buffered bytes after unwatch")
	buf: [32]u8
	rn, _, _, _ := wait_win.pipe_read(a, buf[:])
	testing.expect_value(t, string(buf[:rn]), "kept-bytes")

	// Part 2 (5d): destroy Poll_Set and close/free Pipe while an overlapped read
	// is actively pending (no UAF, no leak).
	c, d, err2 := wait_win.pipe_pair()
	if !testing.expect_value(t, err2, wait.Error.None) do return
	set3: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set3, 4), wait.Error.None) do return
	_, _ = wait.watch(&set3, wait_win.pipe_source(c), proc(_: rawptr, _: wait.Event, _: wait.Ended_Reason) {}, nil, {.Readable})
	wait.wait(&set3, _now_ns() + 5_000_000) // arms pending ReadFile
	wait.destroy(&set3)
	wait_win.pipe_close(c)
	free(c)
	wait_win.pipe_close(d)
	free(d)
}
