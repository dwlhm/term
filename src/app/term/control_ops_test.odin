package term

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"
import proto "../../../packages/session_wire"
import pi "../../platform/procinfo"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import ctrl_feat "../../features/control"
import chrome_splits "../../../packages/splits"

@(private = "file")
ctl_socket_counter: int

Ctl_Socket :: struct {
	dir_buf:  [256]u8,
	path_buf: [300]u8,
	dir:      string,
	path:     string,
}

ctl_socket_open :: proc(s: ^Ctl_Socket, t: ^testing.T) -> bool {
	ctl_socket_counter += 1
	name := fmt.tprintf("termctl-%d-%d", os.get_pid(), ctl_socket_counter)
	dir, derr := plat_ipc.private_dir(s.dir_buf[:], name)
	if derr.kind != .None {
		testing.expectf(t, false, "private control dir: %s", plat_ipc.error_message(derr))
		return false
	}
	path, ok := rt.session_path(s.path_buf[:], dir, "ctl.sock")
	if !ok {
		testing.expect(t, false, "control socket path is too long")
		return false
	}
	s.dir, s.path = dir, path
	os.set_env("TERM_CTL_SOCK", path)
	return true
}

ctl_socket_close :: proc(s: ^Ctl_Socket) {
	os.unset_env("TERM_CTL_SOCK")
	os.remove_all(s.dir)
}

_ctl_test_app :: proc(t: ^testing.T, s: ^Ctl_Socket) -> (app: ^Term_App, at: plat_ipc.Endpoint, ok: bool) {
	app = new(Term_App)
	app.role = .Primary
	sess_feat.session_registry_init(&app.session_reg)
	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	err := app_control_start(app)
	if err.kind != .None {
		testing.expectf(t, false, "app_control_start: %s", plat_ipc.error_message(err))
		tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
		sess_feat.session_registry_destroy(&app.session_reg)
		free(app)
		return nil, {}, false
	}
	aerr: plat_ipc.Error
	at, aerr = rt.control_endpoint(s.path_buf[:])
	if aerr.kind != .None {
		testing.expectf(t, false, "control_endpoint: %s", plat_ipc.error_message(aerr))
		app_control_stop(app)
		tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
		sess_feat.session_registry_destroy(&app.session_reg)
		free(app)
		return nil, {}, false
	}
	return app, at, true
}

_ctl_test_app_close :: proc(app: ^Term_App) {
	app_control_stop(app)
	tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	sess_feat.session_registry_destroy(&app.session_reg)
	free(app)
}

@(private = "file")
Client_Result :: struct {
	reply: string,
	err:   plat_ipc.Error,
	done:  bool,
}

@(private = "file")
Client_Arg :: struct {
	at:     plat_ipc.Endpoint,
	line:   string,
	out:    []u8,
	result: ^Client_Result,
}

@(private = "file")
client_thread :: proc(a: ^Client_Arg) {
	r, e := ctrl_feat.control_request(a.at, a.line, a.out)
	a.result.reply = r
	a.result.err = e
	a.result.done = true
}

run_client :: proc(app: ^Term_App, at: plat_ipc.Endpoint, line: string, out: []u8) -> (reply: string, err: plat_ipc.Error) {
	res := Client_Result{}
	arg := Client_Arg{at = at, line = line, out = out, result = &res}
	thr := thread.create_and_start_with_poly_data(&arg, client_thread)
	if thr == nil do return "", {kind = .Start_Failed, reason = "cannot start client thread"}

	deadline := time.tick_now()._nsec + 2_000_000_000
	for time.tick_now()._nsec < deadline {
		_ = app_control_poll(app)
		time.sleep(1 * time.Millisecond)
		if res.done do break
	}
	thread.join(thr)
	thread.destroy(thr)
	return res.reply, res.err
}

@test
test_control_ping :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)

	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)

	reply_buf: [rt.CONTROL_MAX_REPLY]u8
	reply, cerr := run_client(app, at, "ping", reply_buf[:])
	testing.expect_value(t, cerr.kind, plat_ipc.Error_Kind.None)
	testing.expect(t, strings.has_prefix(reply, "ok\nterm "), "reply prefix")
}

@test
test_control_unknown_verbs :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)

	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)

	for line in ([]string{"ls", "kill 77", "quit", "show", "attach 1", "bogus", "pane split", "tab close", "tab move 1 1"}) {
		reply_buf: [rt.CONTROL_MAX_REPLY]u8
		reply, cerr := run_client(app, at, line, reply_buf[:])
		testing.expect_value(t, cerr.kind, plat_ipc.Error_Kind.None)
		testing.expect(t, strings.has_prefix(reply, "err bad_request"), "unknown or removed command")
	}
}

@test
test_control_view_ls :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)

	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)

	reply_buf: [rt.CONTROL_MAX_REPLY]u8
	reply, cerr := run_client(app, at, "view ls", reply_buf[:])
	testing.expect_value(t, cerr.kind, plat_ipc.Error_Kind.None)
	testing.expect(t, strings.has_prefix(reply, "ok\nVIEW\tTABS\tSESSIONS\tACTIVE\n"), "view ls table")

	reply_tree, terr := run_client(app, at, "view ls --tree", reply_buf[:])
	testing.expect_value(t, terr.kind, plat_ipc.Error_Kind.None)
	testing.expect(t, strings.has_prefix(reply_tree, "ok\nview 1 (active)\n"), "view ls tree")

	// --json is JSON (the old CLI printed the table for it).
	reply_json, jerr := run_client(app, at, "view ls --json", reply_buf[:])
	testing.expect_value(t, jerr.kind, plat_ipc.Error_Kind.None)
	if testing.expect(t, strings.has_prefix(reply_json, "ok\n{"), "view ls --json answers an object") {
		v: View_Json
		testing.expect(t, json.unmarshal(transmute([]u8)reply_json[3:], &v, allocator = context.temp_allocator) == nil && v.view == 1, "it reads back as View_Json")
	}
}

// A tab is named by id, title or "."; a title two tabs share is refused with
// both ids, never guessed.
@test
test_control_tab_refs :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)
	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)

	// Custom titles: the window replaces the others with its panes' titles.
	_, bi := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "", 1)
	dup_a, ai := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "", 2)
	dup_b, ci := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "", 3)
	tabs_feat.tabs_manager_set_custom_title(&app.tabs_mgr, bi, "Build")
	tabs_feat.tabs_manager_set_custom_title(&app.tabs_mgr, ai, "Dup")
	tabs_feat.tabs_manager_set_custom_title(&app.tabs_mgr, ci, "Dup")
	reply_buf: [rt.CONTROL_MAX_REPLY]u8

	reply, _ := run_client(app, at, "tab Build select", reply_buf[:])
	testing.expect_value(t, reply, "ok\n")
	act, active := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	testing.expect(t, active != nil && string(active.title_buf[:active.title_len]) == "Build", "the titled tab is active")

	reply, _ = run_client(app, at, "tab Dup select", reply_buf[:])
	testing.expectf(t, strings.has_prefix(reply, "err bad_request") && strings.contains(reply, fmt.tprintf("%d, %d", dup_a, dup_b)), "ambiguous title names both ids: %q", reply)
	now, _ := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	testing.expect_value(t, now, act)

	reply, _ = run_client(app, at, "tab Nope select", reply_buf[:])
	testing.expect(t, strings.has_prefix(reply, "err not_found"), "an unknown title")
	reply, _ = run_client(app, at, fmt.tprintf("tab %d select", dup_b), reply_buf[:])
	testing.expect_value(t, reply, "ok\n")
}

@test
test_control_tab_rename_and_move :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)

	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)

	tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "First", 1)
	tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "Second", 2)

	reply_buf: [rt.CONTROL_MAX_REPLY]u8
	reply, err := run_client(app, at, "tab . rename Renamed", reply_buf[:])
	testing.expect_value(t, err.kind, plat_ipc.Error_Kind.None)
	testing.expect_value(t, reply, "ok\n")

	reply_move, merr := run_client(app, at, "tab 1 move 1", reply_buf[:])
	testing.expect_value(t, merr.kind, plat_ipc.Error_Kind.None)
	testing.expect_value(t, reply_move, "ok\n")
}

// A title made of digits is reached when no tab has that id; an id wins
// when one does.
@test
test_control_digit_titles :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)
	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)
	_, i := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "", 1)
	tabs_feat.tabs_manager_set_custom_title(&app.tabs_mgr, i, "2024")
	reply_buf: [rt.CONTROL_MAX_REPLY]u8
	reply, _ := run_client(app, at, "tab 2024 select", reply_buf[:])
	testing.expect_value(t, reply, "ok\n")
	_, active := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	testing.expect(t, active != nil && string(active.title_buf[:active.title_len]) == "2024", "the digit title is selected")
}

// "." with a program's surface (OSC 8400) focused acts on the session's own
// pane, never on the surface.
@test
test_control_dot_on_a_surface_is_its_session :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)
	app, _, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)
	sess := new(sess_feat.Terminal_Session)
	defer free(sess)
	root := mux_feat.multiplexer_add_terminal_pane(&app.mux, sess)
	surface := mux_feat.multiplexer_add_terminal_pane(&app.mux, sess, 2)
	tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "", root)
	mux_feat.multiplexer_focus_pane(&app.mux, surface)
	b := strings.builder_make(context.temp_allocator)
	p, _, found := control_session_pane(app, 0, &b)
	testing.expect(t, found && p != nil && p.id == root, "the session's own pane")
	for &pe in app.mux.panes do if pe.session == sess do pe.session = nil // not a real session: nothing to release
}

// A process running inside a confined session cannot use ctl.sock (e.g.
// `tab new` must not spawn an unconfined local-owner session).
@test
test_control_rejects_confined_caller :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)
	old_sdir, had_sdir := os.lookup_env(rt.SESSION_DIR_ENV, context.temp_allocator)
	os.set_env(rt.SESSION_DIR_ENV, s.dir)
	defer {
		if had_sdir do os.set_env(rt.SESSION_DIR_ENV, old_sdir)
		else do os.unset_env(rt.SESSION_DIR_ENV)
	}

	self := i32(posix.getpid())
	sid, sid_ok := pi.proc_sid(self)
	if !testing.expect(t, sid_ok, "own sid") do return
	scratch: proto.Contract_Scratch
	k := proto.narrow_contract(false, false, true, nil, 0, false, &scratch)
	buf: [4096]u8
	w := codec.wire_writer(buf[:])
	codec.ww_u32(&w, rt.GRANT_STATE_MAGIC_4)
	codec.ww_u32(&w, 2) // next_id
	codec.ww_u32(&w, 1) // 1 confinement
	codec.ww_u32(&w, 1) // id
	codec.ww_u32(&w, 7) // session
	codec.ww_i32(&w, sid)
	codec.ww_i32(&w, 0) // holder_pid
	codec.ww_bool(&w, true) // session_live
	codec.ww_str(&w, "worker")
	codec.ww_u32(&w, 0) // parent
	codec.ww_u8(&w, 0)  // kind
	codec.ww_i64(&w, 1) // granted_at
	for _ in proto.Grant_Class do codec.ww_u32(&w, 0)
	proto.enc_contract(&w, k)
	codec.ww_u32(&w, 0) // kept
	codec.ww_u32(&w, 0) // principal uses
	state_path := fmt.tprintf("%s/%s", s.dir, rt.GRANT_STATE_FILE)
	if !testing.expect(t, os.write_entire_file(state_path, codec.wire_bytes_written(&w)) == nil, "write grants.state") do return

	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)

	reply_buf: [rt.CONTROL_MAX_REPLY]u8
	reply, _ := run_client(app, at, "tab new", reply_buf[:])
	testing.expect(t, strings.has_prefix(reply, "err bad_request confined sessions"), "confined caller refused on ctl.sock")
	testing.expect_value(t, len(app.tabs_mgr.entries), 0)
}

@(private = "file")
_No_Focus_Provider :: struct {
	next_id: u32,
}

@(private = "file")
_no_focus_spawn :: proc(user: rawptr, cfg: sess_feat.Session_Config) -> ^sess_feat.Terminal_Session {
	p := (^_No_Focus_Provider)(user)
	p.next_id += 1
	return sess_feat.session_create({cols = u16(max(1, cfg.cols)), rows = u16(max(1, cfg.rows))}, p.next_id, {})
}

@(private = "file")
_no_focus_release :: proc(_: rawptr, sess: ^sess_feat.Terminal_Session, _: bool) {
	sess_feat.session_destroy(sess)
}

@(private = "file")
_no_focus_setup :: proc(t: ^testing.T, s: ^Ctl_Socket, prov: ^_No_Focus_Provider) -> (app: ^Term_App, at: plat_ipc.Endpoint, p1: u32, ok: bool) {
	app, at, ok = _ctl_test_app(t, s)
	if !ok do return
	layout_init(&app.layout)
	app.layout.screen_w, app.layout.screen_h = 1000, 700
	app.layout.metrics.cell_w, app.layout.metrics.cell_h = 10, 20
	app.layout.metrics.pane_pad_x, app.layout.metrics.pane_pad_y, app.layout.metrics.pane_gap = 0, 0, 0
	mux_feat.multiplexer_init(&app.mux, {user = prov, spawn = _no_focus_spawn, release = _no_focus_release})
	p1 = mux_feat.multiplexer_create_terminal_pane(&app.mux, {cols = 80, rows = 24})
	_, idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "one", p1)
	app_select_tab(app, idx)
	return app, at, p1, true
}

@(private = "file")
_no_focus_teardown :: proc(app: ^Term_App) {
	mux_feat.multiplexer_destroy(&app.mux, false)
	_ctl_test_app_close(app)
}

@test
test_control_tab_new_and_split_no_focus :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)

	prov := _No_Focus_Provider{}
	app, at, p1, ok := _no_focus_setup(t, &s, &prov)
	if !ok do return
	defer _no_focus_teardown(app)

	content := layout_compute_content_area(&app.layout)
	want_cols := int((content[2] + 0.5) / app.layout.metrics.cell_w)
	want_rows := int((content[3] + 0.5) / app.layout.metrics.cell_h)
	p1_rect_before := mux_feat.multiplexer_get_pane(&app.mux, p1).rect

	// 1. `tab new --no-focus`: active tab and focused pane stay on tab 1,
	//    while the new tab's pane already gets the window's grid size.
	reply_buf: [rt.CONTROL_MAX_REPLY]u8
	reply, cerr := run_client(app, at, "tab new --no-focus", reply_buf[:])
	testing.expect_value(t, cerr.kind, plat_ipc.Error_Kind.None)
	testing.expect(t, strings.has_prefix(reply, "ok\n"), "tab new --no-focus ok")
	act_idx, _ := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	testing.expect_value(t, act_idx, 0)
	testing.expect_value(t, app.mux.focused_pane_id, p1)
	testing.expect_value(t, len(app.tabs_mgr.entries), 2)
	p2_id := app.tabs_mgr.entries[1].active_pane_id
	p2 := mux_feat.multiplexer_get_pane(&app.mux, p2_id)
	if testing.expect(t, p2 != nil && p2.session != nil, "new tab pane exists") {
		testing.expect_value(t, p2.session.term.grid.col_count, want_cols)
		testing.expect_value(t, p2.session.term.grid.row_count, want_rows)
	}
	testing.expect_value(t, mux_feat.multiplexer_get_pane(&app.mux, p1).rect, p1_rect_before)

	// 2. `session . split --dir h --no-focus`: active tab and focused pane stay
	//    on p1, while the new split pane gets half the width.
	reply, cerr = run_client(app, at, "session . split --dir h --no-focus", reply_buf[:])
	testing.expect_value(t, cerr.kind, plat_ipc.Error_Kind.None)
	testing.expect(t, strings.has_prefix(reply, "ok\n"), "split --no-focus ok")
	act_idx, _ = tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	testing.expect_value(t, act_idx, 0)
	testing.expect_value(t, app.mux.focused_pane_id, p1)
	testing.expect_value(t, app.tabs_mgr.entries[0].active_pane_id, p1)
	leaves: [dynamic]u32
	defer delete(leaves)
	chrome_splits.split_tree_collect_pane_ids(app.tabs_mgr.entries[0].split_tree, &leaves)
	if testing.expect_value(t, len(leaves), 2) {
		p3_id := leaves[1] if leaves[0] == p1 else leaves[0]
		p3 := mux_feat.multiplexer_get_pane(&app.mux, p3_id)
		if testing.expect(t, p3 != nil && p3.session != nil, "split pane exists") {
			testing.expect_value(t, p3.session.term.grid.col_count, want_cols / 2)
			testing.expect_value(t, p3.session.term.grid.row_count, want_rows)
		}
	}

	// 3. Without --no-focus, `tab new` switches active tab and focus as before.
	reply, cerr = run_client(app, at, "tab new", reply_buf[:])
	testing.expect_value(t, cerr.kind, plat_ipc.Error_Kind.None)
	testing.expect(t, strings.has_prefix(reply, "ok\n"), "tab new ok")
	act_idx, _ = tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	testing.expect_value(t, act_idx, 2)
	testing.expect_value(t, app.mux.focused_pane_id, app.tabs_mgr.entries[2].active_pane_id)
}
