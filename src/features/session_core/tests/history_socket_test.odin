package feature_session_core_tests

import "core:fmt"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import hist "../../../../packages/history"
import history_tier "../../history_tier"
import core ".."
import client "../../session_client"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import ipc "../../../../packages/ipc"

@(private = "file")
History_Runner :: struct {
	store: ^hist.History_Store,
	code:  int,
	done:  bool, // atomic
}

@(private = "file")
_pump_until_cond :: proc(r: ^Rig, data: rawptr, ok: proc(r: ^Rig, data: rawptr) -> bool) -> bool {
	for _ in 0 ..< 50 {
		rig_pump(r)
		if ok(r, data) do return true
		time.sleep(10 * time.Millisecond)
	}
	return ok(r, data)
}

@(private = "file")
_wait_socket_alive :: proc(at: ipc.Endpoint) {
	for _ in 0..<400 {
		if ipc.endpoint_alive(at) do return
		time.sleep(5 * time.Millisecond)
	}
}

@(private = "file")
_wait_done_flag :: proc(flag: ^bool, ms: int) -> bool {
	for _ in 0 ..< ms / 10 {
		if sync.atomic_load(flag) do return true
		time.sleep(10 * time.Millisecond)
	}
	return sync.atomic_load(flag)
}

@(private = "file")
_verify_history_queries :: proc(t: ^testing.T, hc: ^client.History_Client, session_id: u32) {
	items, lerr := client.history_client_list(hc, session_id)
	testing.expect(t, lerr.kind == .None, "list ok")
	if testing.expect_value(t, len(items), 3) {
		testing.expect_value(t, items[0].command, "echo first")
		testing.expect_value(t, items[1].command, "echo second")
		testing.expect_value(t, items[2].command, "echo third")
		testing.expect_value(t, items[1].exit_code, 1)
	}

	last_page, rerr := client.history_client_read_page(hc, session_id, .Last, 0, 0, 0)
	testing.expect(t, rerr.kind == .None, "read last ok")
	testing.expect_value(t, last_page.meta.command, "echo third")
	if testing.expect_value(t, len(last_page.lines), 1) {
		testing.expect_value(t, last_page.lines[0], "f")
	}

	nth_page, nerr := client.history_client_read_page(hc, session_id, .Nth, 1, 0, 0)
	testing.expect(t, nerr.kind == .None, "read nth 1 ok")
	testing.expect_value(t, nth_page.meta.command, "echo third")

	if len(items) > 0 {
		id_page, ierr := client.history_client_read_page(hc, session_id, .Id, items[0].id, 0, 0)
		testing.expect(t, ierr.kind == .None, "read id ok")
		testing.expect_value(t, id_page.meta.command, "echo first")
	}

	_verify_history_errors(t, hc, session_id)
}

@(private = "file")
_verify_history_errors :: proc(t: ^testing.T, hc: ^client.History_Client, session_id: u32) {
	_, nf_read_err := client.history_client_read_page(hc, 99999, .Last, 0, 0, 0)
	testing.expect_value(t, nf_read_err.kind, ipc.Error_Kind.Failed)
	testing.expect_value(t, nf_read_err.code, u8(proto.Fail_Code.Not_Found))

	_, bad_req_err := client.history_client_read_page(hc, session_id, proto.History_Sel(9), 0, 0, 0)
	testing.expect_value(t, bad_req_err.kind, ipc.Error_Kind.Failed)
	testing.expect_value(t, bad_req_err.code, u8(proto.Fail_Code.Bad_Request))
}

@(private = "file")
_start_history_runner :: proc(runner: ^History_Runner) -> ^thread.Thread {
	hist.history_init(runner.store, {
		max_total_bytes        = 64 * 1024 * 1024,
		max_block_bytes        = 32 * 1024 * 1024,
		max_blocks_per_session = 500,
	})
	return thread.create_and_start_with_poly_data(runner, proc(rn: ^History_Runner) {
		rn.code = history_tier.history_run_with_store(rn.store)
		sync.atomic_store(&rn.done, true)
	})
}

@(private = "file")
_emit_sample_blocks :: proc(r: ^Rig, store: ^hist.History_Store) {
	_emit_cmd_block(r, "echo first", {"a", "b"}, 0)
	_emit_cmd_block(r, "echo second", {"c", "d", "e"}, 1)
	_emit_cmd_block(r, "echo third", {"f"}, 0)

	_pump_until_cond(r, store, proc(r: ^Rig, data: rawptr) -> bool {
		sh, ok := (^hist.History_Store)(data).sessions[r.s.id]
		return ok && sh.block_count >= 3
	})
}

@(private = "file")
_check_viewer_rejected :: proc(t: ^testing.T, ep: ipc.Endpoint) {
	c_viewer: ipc.Client
	viewer_err := ipc.client_open(&c_viewer, ep, proto.history(), {role = u8(proto.Stream_Role.Viewer)})
	testing.expect(t, viewer_err.kind != .None, "role Viewer rejected on history socket")
	if viewer_err.kind == .None do ipc.client_close(&c_viewer)
}

@(test)
test_history_socket_serve_and_query :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	r: Rig
	testing.expect(t, rig_make(&r), "rig make")
	defer rig_destroy(&r)

	store: hist.History_Store
	defer hist.history_destroy(&store)
	runner := History_Runner{store = &store}
	th := _start_history_runner(&runner)
	defer {
		thread.join(th)
		thread.destroy(th)
	}

	subscribed := _pump_until_cond(&r, nil, proc(r: ^Rig, _: rawptr) -> bool { return r.s.block_sub_mask != {} })
	testing.expect(t, subscribed, "history subscribed")

	_emit_sample_blocks(&r, &store)

	dir_buf: [256]u8
	dir, _ := rt.session_dir(dir_buf[:])
	ep := ipc.Endpoint{dir, rt.HISTORY_SOCKET}
	_wait_socket_alive(ep)

	_check_viewer_rejected(t, ep)

	hc: client.History_Client
	h_err := client.history_client_open(&hc)
	testing.expect(t, h_err.kind == .None, "history_client_open ok")
	defer client.history_client_close(&hc)

	_verify_history_queries(t, &hc, r.s.id)

	ipc.server_close(&r.c.srv)
	testing.expect(t, _wait_done_flag(&runner.done, 3000), "history exited on core close")
	testing.expect_value(t, runner.code, 0)
	testing.expect(t, !ipc.endpoint_alive(ep), "history socket gone after exit")
}

@(private = "file")
_emit_cmd_block :: proc(r: ^Rig, cmd: string, lines: []string, exit_code: i32) {
	out_str := fmt.tprintf("\x1b]133;A\x07$ \x1b]133;B\x07%s\x1b]133;C\x07", cmd)
	core.core_session_output(r.c, r.s, transmute([]u8)out_str)
	for line in lines {
		core.core_session_output(r.c, r.s, transmute([]u8)fmt.tprintf("%s\r\n", line))
	}
	core.core_session_output(r.c, r.s, transmute([]u8)fmt.tprintf("\x1b]133;D;%d\x07", exit_code))
}
