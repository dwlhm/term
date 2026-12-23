package feature_session_core_tests

import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import hist "../../../../packages/history"
import history_tier "../../history_tier"
import core ".."
import rt "../../session_runtime"
import ipc "../../../../packages/ipc"

@(private = "file")
History_Runner :: struct {
	store: ^hist.History_Store,
	code:  int,
	done:  bool, // atomic
}

// _pump_until pumps the rig's core until ok() holds or about 0.5 s pass.
@(private = "file")
_pump_until :: proc(r: ^Rig, data: rawptr, ok: proc(r: ^Rig, data: rawptr) -> bool) -> bool {
	for _ in 0 ..< 50 {
		rig_pump(r)
		if ok(r, data) do return true
		time.sleep(10 * time.Millisecond)
	}
	return ok(r, data)
}

@(test)
test_history_tier_in_process :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)
	store: hist.History_Store
	hist.history_init(&store)
	defer hist.history_destroy(&store)
	runner := History_Runner{store = &store}
	th := thread.create_and_start_with_poly_data(&runner, proc(rn: ^History_Runner) {
		rn.code = history_tier.history_run_with_store(rn.store)
		sync.atomic_store(&rn.done, true)
	})
	subscribed := _pump_until(&r, nil, proc(r: ^Rig, _: rawptr) -> bool { return r.s.block_sub_mask != {} })
	testing.expect(t, subscribed, "history subscribed to session 1")
	_record_seq(t, &r, &store)
	_forget_on_kill(t, &r, &store)
	ipc.server_close(&r.c.srv)
	testing.expect(t, _wait_done(&runner.done, 3000), "history exited on core close")
	testing.expect_value(t, runner.code, 0)
	thread.join(th)
	thread.destroy(th)
}

@(private = "file")
_record_seq :: proc(t: ^testing.T, r: ^Rig, store: ^hist.History_Store) {
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;A\x07$ \x1b]133;B\x07seq 1 5\x1b]133;C\x07"))
	core.core_session_output(r.c, r.s, transmute([]u8)string("1\r\n2\r\n3\r\n4\r\n5\r\n\x1b]133;D;0\x07"))
	_pump_until(r, store, proc(r: ^Rig, data: rawptr) -> bool {
		_, ok := hist.history_last((^hist.History_Store)(data), r.s.id)
		return ok
	})
	b, ok := hist.history_last(store, r.s.id)
	if !testing.expect(t, ok, "history recorded block") do return
	testing.expect_value(t, b.command, "seq 1 5")
	if testing.expect_value(t, len(b.lines), 5) {
		for line, i in b.lines do testing.expect_value(t, line, WANT_SEQ[i])
	}
	testing.expect_value(t, b.exit_code, Maybe(i32)(0))
}

@(private = "file")
WANT_SEQ := [5]string{"1", "2", "3", "4", "5"}

@(private = "file")
_forget_on_kill :: proc(t: ^testing.T, r: ^Rig, store: ^hist.History_Store) {
	Gone :: struct { store: ^hist.History_Store, id: u32 }
	gone := Gone{store, r.s.id}
	core.core_session_kill(r.c, r.s)
	_pump_until(r, &gone, proc(r: ^Rig, data: rawptr) -> bool {
		g := (^Gone)(data)
		return g.id not_in g.store.sessions
	})
	testing.expect(t, gone.id not_in store.sessions, "session removed causes history forget")
}

@(private = "file")
_wait_done :: proc(flag: ^bool, ms: int) -> bool {
	for _ in 0 ..< ms / 10 {
		if sync.atomic_load(flag) do return true
		time.sleep(10 * time.Millisecond)
	}
	return sync.atomic_load(flag)
}

@(test)
test_core_in_tests_bin_does_not_spawn_history :: proc(t: ^testing.T) {
	// tests.bin has not registered as tier dispatcher.
	// rt.spawn_self_as must return false without fork/exec.
	testing.expect(t, !rt.tier_dispatcher_registered(), "tests.bin must not be registered as tier dispatcher")
	log_buf: [256]u8
	log_path, log_err := rt.log_path(log_buf[:], rt.HISTORY_LOG)
	testing.expect_value(t, log_err.kind, ipc.Error_Kind.None)
	spawned := rt.spawn_self_as(rt.TIER_HISTORY_ARGV0, {}, log_path)
	testing.expect(t, !spawned, "spawn_self_as must return false when tier dispatcher is not registered")
}

@(test)
test_core_idle_exit_ignores_derived_client :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	tiers := tiers_start()
	c: ipc.Client
	connected := rt.session_open(&c, .Derived, false).kind == .None
	testing.expect(t, connected, "derived client connected")
	testing.expect(t, tiers_stop(tiers), "core ends with only a derived client left")
	if connected do ipc.client_close(&c)
}
