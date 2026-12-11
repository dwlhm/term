package feature_session_core_tests

import "core:fmt"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import hist "../../history"
import client "../../session_client"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import ipc "../../../../packages/ipc"

@(private = "file")
History_Pagin_Runner :: struct {
	store: ^hist.History_Store,
	code:  int,
	done:  bool, // atomic
}

@(private = "file")
_pump_pagin_until :: proc(r: ^Rig, data: rawptr, ok: proc(r: ^Rig, data: rawptr) -> bool) -> bool {
	for _ in 0 ..< 50 {
		rig_pump(r)
		if ok(r, data) do return true
		time.sleep(10 * time.Millisecond)
	}
	return ok(r, data)
}

@(private = "file")
_wait_pagin_socket :: proc(at: ipc.Endpoint) {
	for _ in 0..<400 {
		if ipc.endpoint_alive(at) do return
		time.sleep(5 * time.Millisecond)
	}
}

@(private = "file")
_wait_pagin_done :: proc(flag: ^bool, ms: int) -> bool {
	for _ in 0 ..< ms / 10 {
		if sync.atomic_load(flag) do return true
		time.sleep(10 * time.Millisecond)
	}
	return sync.atomic_load(flag)
}

@(private = "file")
_ingest_30k_lines :: proc(store: ^hist.History_Store, session_id: u32, lines_buf: []string) {
	for i in 0..<len(lines_buf) {
		lines_buf[i] = fmt.tprintf("line-%05d-abcdefghijklmnopqrstuvwxyz0123456789", i)
	}
	hist.history_ingest(store, proto.Block_Event{
		session_id    = session_id,
		block_id      = 100,
		kind          = .Complete,
		source        = .Osc133,
		command       = "generate-30k",
		has_exit_code = true,
		exit_code     = 0,
		status        = .Ok,
		lines         = lines_buf,
	})
}

@(private = "file")
_verify_read_all_pages :: proc(t: ^testing.T, hc: ^client.History_Client, session_id: u32, expected: []string) {
	meta, lines, err := client.history_client_read_all(hc, session_id, .Last, 0, context.temp_allocator)
	testing.expect(t, err.kind == .None, "read_all ok")
	testing.expect_value(t, meta.id, u32(100))
	testing.expect_value(t, meta.lines, u32(len(expected)))
	if testing.expect_value(t, len(lines), len(expected)) {
		testing.expect_value(t, lines[0], expected[0])
		testing.expect_value(t, lines[14999], expected[14999])
		testing.expect_value(t, lines[len(expected) - 1], expected[len(expected) - 1])
	}
}

@(private = "file")
_start_pagin_history :: proc(runner: ^History_Pagin_Runner) -> ^thread.Thread {
	hist.history_init(runner.store, {
		max_total_bytes        = 64 * 1024 * 1024,
		max_block_bytes        = 32 * 1024 * 1024,
		max_blocks_per_session = 500,
	})
	return thread.create_and_start_with_poly_data(runner, proc(rn: ^History_Pagin_Runner) {
		rn.code = hist.history_run_with_store(rn.store)
		sync.atomic_store(&rn.done, true)
	})
}

@(test)
test_history_large_block_pagination :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 30 * time.Second)
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)

	store: hist.History_Store
	defer hist.history_destroy(&store)
	runner := History_Pagin_Runner{store = &store}
	th := _start_pagin_history(&runner)
	defer {
		thread.join(th)
		thread.destroy(th)
	}

	subscribed := _pump_pagin_until(&r, nil, proc(r: ^Rig, _: rawptr) -> bool { return r.s.block_sub_mask != {} })
	testing.expect(t, subscribed, "history subscribed")

	N_LINES :: 30000
	test_lines := make([]string, N_LINES)
	defer delete(test_lines)
	_ingest_30k_lines(&store, r.s.id, test_lines)

	dir_buf: [256]u8
	dir, _ := rt.session_dir(dir_buf[:])
	_wait_pagin_socket(ipc.Endpoint{dir, rt.HISTORY_SOCKET})

	hc: client.History_Client
	h_err := client.history_client_open(&hc)
	testing.expect(t, h_err.kind == .None, "history_client_open ok")
	defer client.history_client_close(&hc)

	_verify_read_all_pages(t, &hc, r.s.id, test_lines)

	ipc.server_close(&r.c.srv)
	testing.expect(t, _wait_pagin_done(&runner.done, 3000), "history exited on core close")
}
