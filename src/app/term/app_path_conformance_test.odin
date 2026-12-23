package term

// Formal Conformance Tests for FM-5 (AppPath.tla) & Launcher Plan Resolution
// Invariants:
//   A-I1: Session created in core first; app unreachable => session alive + id returned with exit 2 (GUI_Unavailable)
//   A-I2: Closing pane/tab does not kill session (closing != killing)
//   A-I3: <= 1 Term.app starting at a time; concurrent requests invoke launcher exactly once
//   A-I4: Core stores no layout state (layout variables belong strictly to app)
//   A-L1: Each tab new eventually terminates (bounded wait)

import "core:fmt"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import codec "../../../packages/ipc/codec"
import hl "../../../packages/headless"

@(private = "file")
Core_Mock :: struct {
	srv:        plat_ipc.Server,
	set:        plat_ipc.Poll_Set,
	th:         ^thread.Thread,
	done:       bool,
	created_id: u32,
	killed_id:  u32,
}

@(private = "file")
_core_mock_handle_request :: proc(cm: ^Core_Mock, req: plat_ipc.Request) {
	req := req
	if req.kind == u8(proto.MSG_CREATE) {
		cm.created_id = 77
		buf: [8]u8
		w := codec.wire_writer(buf[:])
		codec.ww_u32(&w, 77)
		plat_ipc.reply(&cm.srv, req, codec.wire_bytes_written(&w))
	} else if req.kind == u8(proto.MSG_KILL) {
		r := plat_ipc.request_peek(&req)
		cm.killed_id = codec.wr_u32(&r)
		plat_ipc.reply(&cm.srv, req, nil)
	} else {
		plat_ipc.reply(&cm.srv, req, nil)
	}
}

@(private = "file")
_core_mock_worker :: proc(data: rawptr) {
	cm := (^Core_Mock)(data)
	for !cm.done {
		plat_ipc.poll_set_wait(&cm.set, time.tick_now()._nsec + 10_000_000)
		for ev in plat_ipc.server_next(&cm.srv) {
			#partial switch e in ev {
			case plat_ipc.Request:
				_core_mock_handle_request(cm, e)
			}
		}
	}
}

@test
test_A_I1_session_created_first_and_retained_on_unreachable_app :: proc(t: ^testing.T) {
	dir := fmt.aprintf("/tmp/tai1-%d", posix.getpid())
	defer { os.remove_all(dir); delete(dir) }
	testing.expect(t, os.make_directory(dir, {.Read_User, .Write_User, .Execute_User}) == nil, "dir")

	old_dir, had_dir := os.lookup_env("TERM_SESSION_DIR", context.allocator)
	defer {
		if had_dir do os.set_env("TERM_SESSION_DIR", old_dir)
		else do os.unset_env("TERM_SESSION_DIR")
		delete(old_dir)
	}
	os.set_env("TERM_SESSION_DIR", dir)

	cm: Core_Mock
	testing.expect_value(t, plat_ipc.poll_set_init(&cm.set, 8).kind, plat_ipc.Error_Kind.None)
	defer plat_ipc.poll_set_destroy(&cm.set)

	at: plat_ipc.Endpoint = {dir, rt.CORE_SOCKET}
	testing.expect_value(t, plat_ipc.server_open(&cm.srv, at, proto.session(), &cm.set).kind, plat_ipc.Error_Kind.None)
	defer plat_ipc.server_close(&cm.srv)

	cm.th = thread.create_and_start_with_data(&cm, _core_mock_worker)
	defer {
		cm.done = true
		thread.join(cm.th)
		thread.destroy(cm.th)
	}

	old_launcher := app_launcher
	defer app_launcher = old_launcher
	app_launcher = proc(_: string) -> bool { return false }

	code := app_cli_window("tab", []string{"new", "--", "sleep", "10"})
	testing.expect_value(t, code, 2)
	testing.expect_value(t, cm.created_id, 77)
	testing.expect_value(t, cm.killed_id, 0)
}

@test
test_A_I2_closing_pane_and_tab_does_not_kill_session :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	tabs_feat.tabs_manager_init(&app.tabs_mgr, {0, 0, 800, 36})
	defer tabs_feat.tabs_manager_destroy(&app.tabs_mgr)

	sess := new(sess_feat.Terminal_Session)
	defer free(sess)

	append(&app.mux.panes, mux_feat.Pane_Entry{id = 1, kind = .Terminal, session = sess})
	defer delete(app.mux.panes)
	_, _ = tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "TestTab", 1)

	control_detach_pane(app, 1)
	testing.expect_value(t, len(app.mux.panes), 0)
	testing.expect(t, !hl.session_exited(sess), "session must remain alive (A-I2)")
}

@(private = "file")
_a_i3_launcher_calls: int

@(private = "file")
_a_i3_mock_launcher :: proc(session_dir: string) -> bool {
	sync.atomic_add(&_a_i3_launcher_calls, 1)
	time.sleep(60 * time.Millisecond)
	return true
}

@test
test_A_I3_concurrent_app_start_invokes_launcher_exactly_once :: proc(t: ^testing.T) {
	dir := fmt.aprintf("/tmp/tai3-%d", posix.getpid())
	defer { os.remove_all(dir); delete(dir) }
	testing.expect(t, os.make_directory(dir, {.Read_User, .Write_User, .Execute_User}) == nil, "dir")

	old_dir, had_dir := os.lookup_env("TERM_SESSION_DIR", context.allocator)
	defer {
		if had_dir do os.set_env("TERM_SESSION_DIR", old_dir)
		else do os.unset_env("TERM_SESSION_DIR")
		delete(old_dir)
	}
	os.set_env("TERM_SESSION_DIR", dir)

	old_launcher := app_launcher
	defer app_launcher = old_launcher
	app_launcher = _a_i3_mock_launcher
	sync.atomic_store(&_a_i3_launcher_calls, 0)

	thr1 := thread.create_and_start_with_data(rawptr(nil), proc(_: rawptr) {
		app_ensure_running(120 * time.Millisecond)
	})
	thr2 := thread.create_and_start_with_data(rawptr(nil), proc(_: rawptr) {
		app_ensure_running(120 * time.Millisecond)
	})
	thread.join(thr1)
	thread.join(thr2)
	thread.destroy(thr1)
	thread.destroy(thr2)

	testing.expect_value(t, sync.atomic_load(&_a_i3_launcher_calls), 1)
}

@test
test_A_I4_core_has_no_layout_state :: proc(t: ^testing.T) {
	testing.expect(t, reflect.struct_field_by_name(proto.Session_Row, "tab").name == "")
	testing.expect(t, reflect.struct_field_by_name(proto.Session_Row, "pane").name == "")
	testing.expect(t, reflect.struct_field_by_name(proto.Session_Row, "view").name == "")
	testing.expect(t, reflect.struct_field_by_name(proto.Session_Row, "group").name == "")
	testing.expect(t, reflect.struct_field_by_name(Term_App, "tabs_mgr").name != "")
	testing.expect(t, reflect.struct_field_by_name(Term_App, "mux").name != "")
}

@test
test_A_L1_tab_new_bounded_termination :: proc(t: ^testing.T) {
	dir := fmt.aprintf("/tmp/tal1-%d", posix.getpid())
	defer { os.remove_all(dir); delete(dir) }
	testing.expect(t, os.make_directory(dir, {.Read_User, .Write_User, .Execute_User}) == nil, "dir")

	old_dir, had_dir := os.lookup_env("TERM_SESSION_DIR", context.allocator)
	defer {
		if had_dir do os.set_env("TERM_SESSION_DIR", old_dir)
		else do os.unset_env("TERM_SESSION_DIR")
		delete(old_dir)
	}
	os.set_env("TERM_SESSION_DIR", dir)

	old_launcher := app_launcher
	defer app_launcher = old_launcher
	app_launcher = proc(_: string) -> bool { return false }

	start := time.tick_now()
	ready, launched := app_ensure_running(50 * time.Millisecond)
	elapsed := time.duration_milliseconds(time.tick_diff(start, time.tick_now()))

	testing.expect(t, !ready, "unreachable app must return ready=false")
	testing.expect(t, launched, "launcher was invoked")
	testing.expect(t, elapsed < 2000.0, "must terminate within bounded timeout")
}

@test
test_launch_plan_resolution :: proc(t: ^testing.T) {
	p1, ok1 := app_resolve_launch_plan("/project/term/bin/term", "darwin")
	testing.expect(t, ok1 && p1.kind == .Spawn_Exe)
	testing.expect_value(t, p1.prog, "/project/term/bin/term")
	testing.expect_value(t, p1.argv0, "term")

	p2, ok2 := app_resolve_launch_plan("/Applications/Term.app/Contents/MacOS/term", "darwin")
	testing.expect(t, ok2 && p2.kind == .Open_Bundle)
	testing.expect_value(t, p2.bundle, "/Applications/Term.app")
	testing.expect_value(t, p2.prog, "open")

	p3, ok3 := app_resolve_launch_plan("/usr/bin/term", "linux")
	testing.expect(t, ok3 && p3.kind == .Spawn_Exe)
	testing.expect_value(t, p3.prog, "/usr/bin/term")
	testing.expect_value(t, p3.argv0, "term")

	_, ok4 := app_resolve_launch_plan("", "darwin")
	testing.expect(t, !ok4)
}

@test
test_app_lock_security :: proc(t: ^testing.T) {
	dir := fmt.aprintf("/tmp/tlk-%d", posix.getpid())
	defer { os.remove_all(dir); delete(dir) }
	_ = os.make_directory(dir, {.Read_User, .Write_User, .Execute_User})

	long_dir: [520]u8
	for i in 0 ..< len(long_dir) do long_dir[i] = 'a'
	fd, ok := _app_lock_acquire(string(long_dir[:]))
	testing.expect(t, !ok && fd < 0)

	lock_path := fmt.aprintf("%s/app_start.lock", dir)
	defer delete(lock_path)
	c_path := strings.clone_to_cstring(lock_path, context.temp_allocator)
	bad_fd := posix.open(c_path, {.RDWR, .CREAT}, {.IRUSR, .IWUSR, .IROTH})
	posix.close(bad_fd)

	fd2, ok2 := _app_lock_acquire(dir)
	testing.expect(t, !ok2 && fd2 < 0)
}
