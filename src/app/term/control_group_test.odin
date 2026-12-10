package term

// Tab groups in Term.app: closing a group never ends a session (A-I2), auto-grouping never
// pulls a manually moved tab back, and group verbs answer with the catalog's error codes.

import "core:fmt"
import "core:strings"
import "core:testing"

import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import mux_feat "../../features/multiplexer"
import proto "../../features/session_proto"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"
import plat_ipc "../../../packages/ipc"

@(private = "file")
Group_Rel :: struct {
	killed: int,
	kept:   [dynamic]^sess_feat.Terminal_Session,
}

@(private = "file")
_group_test_app :: proc(rel: ^Group_Rel) -> ^Term_App {
	app := new(Term_App)
	app.running, app.role = true, .Primary
	tabs_feat.tabs_manager_init(&app.tabs_mgr, {0, 0, 800, 30})
	app.mux.provider = {user = rel, release = proc(user: rawptr, sess: ^sess_feat.Terminal_Session, kill: bool) {
		r := (^Group_Rel)(user)
		if kill { r.killed += 1 } else { append(&r.kept, sess) }
	}}
	return app
}

@(private = "file")
_group_test_app_free :: proc(app: ^Term_App, rel: ^Group_Rel) {
	for p in app.mux.panes do if p.session != nil do free(p.session)
	for s in rel.kept do free(s)
	delete(rel.kept)
	delete(app.mux.panes)
	tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	free(app)
}

// _group_add_tab adds a tab showing one pane whose session reports cwd (empty = no cwd).
@(private = "file")
_group_add_tab :: proc(app: ^Term_App, pane_id: u32, cwd: string) -> ^sess_feat.Terminal_Session {
	sess := new(sess_feat.Terminal_Session)
	sess.cwd_len = copy(sess.cwd_buf[:], cwd)
	append(&app.mux.panes, mux_feat.Pane_Entry{id = pane_id, kind = .Terminal, session = sess})
	_, _ = tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "t", pane_id)
	return sess
}

@(test)
test_A_I2_group_close_keeps_sessions :: proc(t: ^testing.T) {
	rel: Group_Rel
	app := _group_test_app(&rel)
	defer _group_test_app_free(app, &rel)
	_ = _group_add_tab(app, 1, "file:///usr/lib")
	_ = _group_add_tab(app, 2, "file:///usr/lib")
	_ = _group_add_tab(app, 3, "")
	_ = app_sync_tabs_group(app)
	gid := app.tabs_mgr.entries[0].group_id
	testing.expect(t, gid > 0, "two tabs in one project make an auto group")

	b := strings.builder_make(context.temp_allocator)
	testing.expect(t, control_op_group_close(app, gid, "", "", &b), "close ok")
	testing.expect_value(t, len(rel.kept), 2)
	testing.expect_value(t, rel.killed, 0)
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect(t, tabs_feat.tabs_manager_find_group(&app.tabs_mgr, gid) == nil, "group removed")
}

@(private = "file")
_r22_calls: int

@(private = "file")
_r22_exists :: proc(path: string) -> bool {
	_r22_calls += 1
	return path == "/usr/lib/.git" || path == "/usr/alt/.git"
}

@(private = "file")
_r22_realpath :: proc(path: string, out: []u8) -> (string, bool) {
	_r22_calls += 1
	if strings.contains(path, "missing") do return "", false
	return string(out[:copy(out, path)]), len(path) > 0
}

@(test)
test_auto_grouping_by_project_and_manual_move_stays :: proc(t: ^testing.T) {
	rel: Group_Rel
	app := _group_test_app(&rel)
	defer _group_test_app_free(app, &rel)
	_r22_calls = 0
	app.tabs_mgr.project_exists_proc = _r22_exists
	app.tabs_mgr.project_realpath_proc = _r22_realpath

	_ = _group_add_tab(app, 1, "file:///usr/lib")
	s2 := _group_add_tab(app, 2, "file:///usr/lib")
	_ = _group_add_tab(app, 3, "")
	for _ in 0..<50 do _ = app_sync_tabs_group(app)
	testing.expect_value(t, _r22_calls, 4)
	auto := app.tabs_mgr.entries[0].group_id
	testing.expect_value(t, tabs_feat.tabs_manager_tab_count_for_group(&app.tabs_mgr, auto), 2)
	testing.expect_value(t, tabs_feat.group_name(tabs_feat.tabs_manager_find_group(&app.tabs_mgr, auto)), "lib")
	testing.expect_value(t, app.tabs_mgr.entries[2].group_id, 0)

	named, _ := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "work", .Named)
	moved := app.tabs_mgr.entries[0].id
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, moved, named, true)
	testing.expect(t, app_sync_tabs_group(app), "leaving one auto tab dissolves its auto group")
	testing.expect(t, !app_sync_tabs_group(app), "subsequent sync is a no-op")
	testing.expect(t, tabs_feat.tabs_manager_find_group(&app.tabs_mgr, auto) == nil, "auto group removed")
	testing.expect_value(t, tabs_feat.tabs_manager_tab_count_for_group(&app.tabs_mgr, named), 1)
	testing.expect_value(t, _r22_calls, 4)

	s2.cwd_len = copy(s2.cwd_buf[:], "file:///usr/alt")
	_ = app_sync_tabs_group(app)
	testing.expect_value(t, _r22_calls, 6)
	testing.expect(t, app.tabs_mgr.entries[0].group_id == named, "manual tab stays in named group")

	_ = _group_add_tab(app, 4, "file:///missing/dir")
	for _ in 0..<50 do _ = app_sync_tabs_group(app)
	testing.expect_value(t, _r22_calls, 7)

	t_long := &app.tabs_mgr.entries[3]
	t_long.cwd_checked = false
	for i in 0..<len(t_long.cached_cwd_buf) do t_long.cached_cwd_buf[i] = 'a'
	t_long.cached_cwd_len = len(t_long.cached_cwd_buf)
	calls_before := _r22_calls
	for _ in 0..<50 do _, _, _ = _resolve_tab_project(app, t_long)
	testing.expect(t, _r22_calls - calls_before <= 1, "long cwd resolves at most once")
}

@(test)
test_auto_group_requires_at_least_two_tabs :: proc(t: ^testing.T) {
	rel: Group_Rel
	app := _group_test_app(&rel)
	defer _group_test_app_free(app, &rel)
	app.tabs_mgr.project_exists_proc = _r22_exists
	app.tabs_mgr.project_realpath_proc = _r22_realpath

	// One tab in a project -> no auto group.
	_ = _group_add_tab(app, 1, "file:///usr/lib")
	testing.expect(t, !app_sync_tabs_group(app), "single tab creates no group")
	testing.expect_value(t, len(app.tabs_mgr.groups), 0)
	testing.expect_value(t, app.tabs_mgr.entries[0].group_id, u32(0))

	// Two tabs in different projects -> no auto group.
	s2 := _group_add_tab(app, 2, "file:///usr/alt")
	testing.expect(t, !app_sync_tabs_group(app), "tabs in different projects create no group")
	testing.expect_value(t, len(app.tabs_mgr.groups), 0)
	testing.expect_value(t, app.tabs_mgr.entries[0].group_id, u32(0))
	testing.expect_value(t, app.tabs_mgr.entries[1].group_id, u32(0))

	// Second tab enters the same project -> both in one auto group.
	s2.cwd_len = copy(s2.cwd_buf[:], "file:///usr/lib")
	testing.expect(t, app_sync_tabs_group(app), "second tab in same project creates auto group")
	testing.expect_value(t, len(app.tabs_mgr.groups), 1)
	gid := app.tabs_mgr.entries[0].group_id
	testing.expect(t, gid > 0, "auto group assigned")
	testing.expect_value(t, app.tabs_mgr.entries[1].group_id, gid)
	testing.expect_value(t, tabs_feat.tabs_manager_tab_count_for_group(&app.tabs_mgr, gid), 2)

	// Close one of the two -> remaining tab ungrouped, auto group removed.
	testing.expect(t, tabs_feat.tabs_manager_close_tab(&app.tabs_mgr, 1), "close second tab")
	testing.expect(t, app_sync_tabs_group(app), "closing second tab dissolves auto group")
	testing.expect_value(t, len(app.tabs_mgr.groups), 0)
	testing.expect_value(t, app.tabs_mgr.entries[0].group_id, u32(0))

	// Manual tab + one auto tab of the same project -> no auto group.
	_ = _group_add_tab(app, 3, "file:///usr/lib")
	named, ok := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "work", .Named)
	testing.expect(t, ok, "create named group")
	testing.expect(t, tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[0].id, named, true), "assign manual tab")
	testing.expect(t, !app_sync_tabs_group(app), "manual tab does not count toward auto group")
	testing.expect_value(t, len(app.tabs_mgr.groups), 1)
	testing.expect_value(t, app.tabs_mgr.entries[0].group_id, named)
	testing.expect_value(t, app.tabs_mgr.entries[1].group_id, u32(0))
}

@(test)
test_group_ls_shows_worst_status :: proc(t: ^testing.T) {
	rel: Group_Rel
	app := _group_test_app(&rel)
	defer _group_test_app_free(app, &rel)
	sess := _group_add_tab(app, 1, "")
	_, _ = tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "u", 2)
	sess.program_status.state = .Blocked
	gid, _ := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "work", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[0].id, gid, true)

	b := strings.builder_make(context.temp_allocator)
	_ = control_op_group_ls(app, "", false, &b)
	testing.expect_value(t, strings.to_string(b), "ok\nID\tNAME\tORIGIN\tTABS\tSTATUS\n1\twork\tnamed\t1\twaiting\n")

	sess.program_status.state = .Error
	b = strings.builder_make(context.temp_allocator)
	_ = control_op_group_ls(app, "", false, &b)
	testing.expect(t, strings.has_suffix(strings.to_string(b), "\t1\tfailed\n"), "a program error outranks waiting")
}

@(test)
test_group_verbs_error_codes :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)

	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)
	_, _ = tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "First", 1)

	long := "0123456789012345678901234567890123456789012345678901234567890123"
	cases := [?]struct { line, want: string }{
		{"group close 99", "err not_found"}, {"group rename 99 x", "err not_found"},
		{"group rename 1", "err bad_request"}, {"group new --view 2", "err not_found"},
		{fmt.tprintf("group new --name %s", long), "err bad_request"},
		{"tab move 99 --group 1", "err not_found"}, {"tab move 1 --group 99", "err not_found"},
		{"tab move 1 --group", "err bad_request"}, {"tab new --group 99", "err not_found"},
	}
	for c in cases {
		reply_buf: [proto.CONTROL_MAX_REPLY]u8
		reply, err := run_client(app, at, c.line, reply_buf[:])
		testing.expect_value(t, err.kind, plat_ipc.Error_Kind.None)
		testing.expectf(t, strings.has_prefix(reply, c.want), "%q: got %q, want prefix %q", c.line, reply, c.want)
	}
}

@(test)
test_group_verbs_happy_path_over_socket :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)

	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)

	reply_buf: [proto.CONTROL_MAX_REPLY]u8
	reply, err := run_client(app, at, "group new --name proj", reply_buf[:])
	testing.expect_value(t, err.kind, plat_ipc.Error_Kind.None)
	testing.expect_value(t, reply, "ok\n1\n")

	json, jerr := run_client(app, at, "group ls --json", reply_buf[:])
	testing.expect_value(t, jerr.kind, plat_ipc.Error_Kind.None)
	testing.expect_value(t, json, "ok\n[{\"id\":1,\"name\":\"proj\",\"origin\":\"named\",\"tabs\":0,\"status\":\"idle\"}]\n")

	rn, rerr := run_client(app, at, "group rename 1 renamed", reply_buf[:])
	testing.expect_value(t, rerr.kind, plat_ipc.Error_Kind.None)
	testing.expect_value(t, rn, "ok\n")
}

@(test)
test_group_label_props_follow_strip_and_status :: proc(t: ^testing.T) {
	rel: Group_Rel
	app := _group_test_app(&rel)
	defer _group_test_app_free(app, &rel)
	sess := _group_add_tab(app, 1, "")
	_ = _group_add_tab(app, 2, "")
	_ = _group_add_tab(app, 3, "")
	sess.program_status.state = .Blocked
	work, _ := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "work", .Named)
	idle, _ := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "idle", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[0].id, work, true)
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[2].id, idle, true)
	_ = tabs_feat.tabs_manager_select_tab(&app.tabs_mgr, 0)

	facts: [3]Tab_Facts
	for i in 0..<3 {
		facts[i] = app_tab_facts(&app.tabs_mgr.entries[i], &app.mux)
	}
	labels: [comp.MAX_RESOLVED_TABS]comp.Group_Label_Props
	testing.expect_value(t, tab_group_label_props(&app.tabs_mgr, facts[:], &labels), 2)
	testing.expect_value(t, labels[0].name, "work")
	testing.expect_value(t, labels[0].first_tab, 0)
	testing.expect_value(t, labels[0].status, comp.Group_Label_Status.Waiting)
	testing.expect_value(t, labels[1].name, "idle")
	testing.expect_value(t, labels[1].first_tab, 2)
	testing.expect_value(t, labels[1].status, comp.Group_Label_Status.Idle)
	testing.expect(t, labels[0].active && !labels[1].active, "active status")
}

@(test)
test_group_label_click_focuses_last_active_tab :: proc(t: ^testing.T) {
	rel: Group_Rel
	app := _group_test_app(&rel)
	defer _group_test_app_free(app, &rel)
	_ = _group_add_tab(app, 1, "")
	_ = _group_add_tab(app, 2, "")
	_ = _group_add_tab(app, 3, "")
	gid, _ := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "work", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[0].id, gid, true)
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[2].id, gid, true)
	_ = tabs_feat.tabs_manager_select_tab(&app.tabs_mgr, 2)
	_ = tabs_feat.tabs_manager_select_tab(&app.tabs_mgr, 1)

	app_group_focus(app, gid)
	app_group_focus(app, 99)
	testing.expect_value(t, app.tabs_mgr.active_idx, 2)
}

@(test)
test_grouped_strip_slot_left_matches_component_resolve :: proc(t: ^testing.T) {
	rel: Group_Rel
	app := _group_test_app(&rel)
	defer _group_test_app_free(app, &rel)
	app.layout.screen_w = 1600
	app.layout.tab_bar_anim_t = 1.0

	for id in u32(1)..=u32(6) {
		_ = _group_add_tab(app, id, "")
	}
	ga, _ := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "alpha", .Named)
	gb, _ := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "beta", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[0].id, ga, true)
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[1].id, ga, true)
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[3].id, gb, true)
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[4].id, gb, true)
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[5].id, gb, true)

	items_buf: [comp.MAX_RESOLVED_TABS]comp.Tab_Item_Props
	groups_buf: [comp.MAX_RESOLVED_TABS]comp.Group_Label_Props
	pill_buf: [64]u8
	props, ok := tab_bar_view_props(&app.layout, &app.tabs_mgr, nil, nil, &items_buf, &groups_buf, &pill_buf, &app.mux)
	testing.expect(t, ok, "tab_bar_view_props must succeed")
	testing.expect_value(t, len(props.groups), 2)
	testing.expect_value(t, props.groups[0].first_tab, 0)
	testing.expect_value(t, props.groups[0].last_tab, 1)
	testing.expect_value(t, props.groups[1].first_tab, 3)
	testing.expect_value(t, props.groups[1].last_tab, 5)

	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, app.layout.screen_w, app.layout.screen_h)
	res := comp.tab_bar_resolve(&scene, props)
	testing.expect(t, ui.ui_verify_scene(&scene).ok, "resolved grouped strip must verify")

	g := tab_bar_geometry(&app.layout, 0)
	for i in 0..<6 {
		app_x := g.tabs_x + tab_bar_slot_left(g, &app.layout.tab_leads, i) - app.layout.tab_scroll_offset
		comp_x := ui.box_rect(res.items[i].card_box)[0]
		testing.expect_value(t, app_x, comp_x)
	}
	testing.expect_value(t, app.layout.tab_trailing_pad, comp.GROUP_TRAY_PAD_X * app.layout.metrics.scale)
}
