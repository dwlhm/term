#+build windows
package wait_host_tests

// Real-OS contract tests for packages/wait on Windows (driver/windows).

import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import wait "../../.."
import host ".."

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
