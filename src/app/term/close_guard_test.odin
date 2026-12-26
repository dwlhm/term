package term

// Closing tabs and panes never ends a running program unasked (close-guard).

import "core:testing"
import "vendor:sdl3"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

@(private = "file")
Guard_Release :: struct { killed, kept: [dynamic]^sess_feat.Terminal_Session }

// _guard_app: n tabs of one terminal pane each; pane i shows session 10+i.
// Releases are recorded, not performed.
@(private = "file")
_guard_app :: proc(n: int, rel: ^Guard_Release) -> ^Term_App {
	app := new(Term_App)
	app.running, app.role = true, .Primary
	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	app.mux.provider = {user = rel, release = proc(user: rawptr, sess: ^sess_feat.Terminal_Session, kill: bool) {
		r := (^Guard_Release)(user)
		append(&r.killed if kill else &r.kept, sess)
	}}
	for i in 0..<n {
		sess := new(sess_feat.Terminal_Session)
		app.clients.local.links[i] = {state = .Attached, id = u32(10 + i), sess = sess}
		append(&app.mux.panes, mux_feat.Pane_Entry{id = u32(i + 1), kind = .Terminal, session = sess})
		tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "t", u32(i + 1))
	}
	return app
}

@(private = "file")
_guard_app_free :: proc(app: ^Term_App, rel: ^Guard_Release) {
	for i in 0..<len(app.clients.local.links) do if app.clients.local.links[i].sess != nil do free(app.clients.local.links[i].sess)
	delete(rel.killed); delete(rel.kept)
	tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	delete(app.mux.panes)
	free(app)
}

// _answer replays the flow as if the core's LIST answer came in time (the
// test app has no core, so the request fell back to asking about every
// pane): session ids in busy run a program.
@(private = "file")
_answer :: proc(app: ^Term_App, busy: ..u32) {
	app.quit.phase, app.quit.count = .Waiting, 0
	quit_dialog_close(&app.quit.dialog)
	for id in busy do app_quit_note_row(app, {id = id, state = .Running, active = true, title = "sleep"})
	app_quit_rows_arrived(app)
}

// ⌘W on a tab running a program asks; Enter keeps it running (EC-1, Q1).
@(test)
test_close_tab_with_running_program_asks :: proc(t: ^testing.T) {
	rel: Guard_Release
	app := _guard_app(2, &rel)
	defer _guard_app_free(app, &rel)
	app.tabs_mgr.active_idx = 1
	sess := app.clients.local.links[1].sess

	app_execute_action(app, .Tab_Close)
	testing.expect_value(t, len(app.tabs_mgr.entries), 2)
	testing.expect_value(t, len(rel.killed), 0)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Asking)
	title, action := end_dialog_words(&app.quit)
	testing.expect_value(t, title, "Close Tab?")
	testing.expect_value(t, action, "Close")

	quit_dialog_handle_key(app, sdl3.K_RETURN)
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect_value(t, len(rel.killed), 0)
	testing.expect(t, len(rel.kept) == 1 && rel.kept[0] == sess, "the program keeps running in the background")
	testing.expect_value(t, app.running, true)
}

// Kill chosen in the dialog ends it; Esc closes nothing (EC-2, EC-5).
@(test)
test_close_tab_kill_or_cancel :: proc(t: ^testing.T) {
	rel: Guard_Release
	app := _guard_app(2, &rel)
	defer _guard_app_free(app, &rel)
	app_request_close_tabs(app, 1)
	quit_dialog_handle_key(app, sdl3.K_ESCAPE)
	testing.expect_value(t, len(app.tabs_mgr.entries), 2)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Idle)

	app_request_close_tabs(app, 1)
	quit_dialog_handle_key(app, sdl3.K_SPACE)
	quit_dialog_handle_key(app, sdl3.K_RETURN)
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect_value(t, len(rel.killed), 1)
	testing.expect_value(t, len(rel.kept), 0)
}

// A shell idle at its prompt closes at once, no dialog (EC-3, Q2).
@(test)
test_close_idle_tab_closes_at_once :: proc(t: ^testing.T) {
	rel: Guard_Release
	app := _guard_app(2, &rel)
	defer _guard_app_free(app, &rel)
	app_request_close_tabs(app, 1)
	_answer(app) // the core: nothing runs
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect_value(t, len(rel.killed), 1)
	testing.expect(t, !app.quit.dialog.anim.visible, "no dialog")
}

// Close Other Tabs asks once, only about the programs in those tabs (EC-4,
// EC-11, Q3); the kept tab is untouched.
@(test)
test_close_other_tabs_asks_once :: proc(t: ^testing.T) {
	rel: Guard_Release
	app := _guard_app(3, &rel)
	defer _guard_app_free(app, &rel)
	app_close_other_tabs(app, 0)
	_answer(app, 10, 11, 12) // 10 runs too, but its tab stays
	testing.expect_value(t, app.quit.phase, Quit_Phase.Asking)
	testing.expect_value(t, app.quit.count, 2)
	quit_dialog_handle_key(app, sdl3.K_RETURN)
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect_value(t, app.tabs_mgr.entries[0].active_pane_id, u32(1))
	testing.expect_value(t, len(rel.kept), 2)
	testing.expect_value(t, len(rel.killed), 0)
}

// Closing a group asks once for its tabs, then removes it; cancelling keeps
// both, and an empty group goes at once.
@(test)
test_close_group_asks_then_removes_it :: proc(t: ^testing.T) {
	rel: Guard_Release
	app := _guard_app(3, &rel)
	defer _guard_app_free(app, &rel)
	web, _ := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "web", .Named)
	for i in 1..=2 do _ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, app.tabs_mgr.entries[i].id, web, true)

	app_request_close_group(app, web)
	_answer(app, 11, 12)
	testing.expect_value(t, app.quit.count, 2)
	title, _ := end_dialog_words(&app.quit)
	testing.expect_value(t, title, "Close Group?")
	quit_dialog_handle_key(app, sdl3.K_ESCAPE)
	testing.expect_value(t, len(app.tabs_mgr.entries), 3)
	testing.expect(t, tabs_feat.tabs_manager_find_group(&app.tabs_mgr, web) != nil, "cancel keeps the group")

	app_request_close_group(app, web)
	_answer(app, 11)
	quit_dialog_handle_key(app, sdl3.K_RETURN)
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect(t, tabs_feat.tabs_manager_find_group(&app.tabs_mgr, web) == nil, "the group is gone")

	empty, _ := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "empty", .Named)
	app_request_close_group(app, empty)
	testing.expect(t, tabs_feat.tabs_manager_find_group(&app.tabs_mgr, empty) == nil, "nothing to ask about")
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Idle)
	app_request_close_group(app, 999)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Idle)
}

// Killing a background session always asks, offers no "keep", and touches no tab.
@(test)
test_kill_background_session_always_asks :: proc(t: ^testing.T) {
	rel: Guard_Release
	app := _guard_app(1, &rel)
	defer _guard_app_free(app, &rel)
	sess_feat.session_registry_init(&app.session_reg)
	defer sess_feat.session_registry_destroy(&app.session_reg)
	sess_feat.session_registry_apply_row(&app.session_reg, {id = 7, state = .Prompt, process = "zsh", cwd = "/src"}, "", false)

	app_request_kill_session(app, 8)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Idle)
	app_request_kill_session(app, 7)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Asking)
	testing.expect_value(t, sess_feat.registry_text(&app.quit.candidates[0].title), "zsh")
	quit_dialog_handle_key(app, sdl3.K_SPACE)
	testing.expect(t, !app.quit.candidates[0].keep, "nothing to keep")
	app_execute_action(app, .Tab_Close)
	testing.expect_value(t, app.quit.kind, End_Kind.Kill_Session)

	quit_dialog_handle_key(app, sdl3.K_ESCAPE)
	testing.expect(t, sess_feat.session_registry_find(&app.session_reg, 7, "") != nil, "cancel keeps it")
	testing.expect_value(t, app.quit.phase, Quit_Phase.Idle)

	// This app has no core and so no room to queue the request: the session stays listed.
	app_request_kill_session(app, 7)
	quit_dialog_handle_key(app, sdl3.K_RETURN)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Idle)
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect_value(t, len(rel.killed) + len(rel.kept), 0)
}

// ⇧⌘W on a pane asks the same way; a second close while asking is ignored
// (EC-6).
@(test)
test_close_pane_asks_and_ignores_a_second_close :: proc(t: ^testing.T) {
	rel: Guard_Release
	app := _guard_app(2, &rel)
	defer _guard_app_free(app, &rel)
	app.mux.focused_pane_id = 2
	app_execute_action(app, .Pane_Close)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Asking)
	app_execute_action(app, .Tab_Close)
	app_execute_action(app, .App_Quit)
	testing.expect_value(t, app.quit.kind, End_Kind.Close_Pane)
	quit_dialog_handle_key(app, sdl3.K_RETURN)
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect_value(t, len(rel.kept), 1)
	testing.expect_value(t, app.running, true)
}

// Moving a tab to a new window (menu or tear-off) hands its session over:
// this window lets go of it, never kills it, and keeps no pointer to it
// (EC-9, EC-10, Q4). The last tab keeps showing it.
@(test)
test_tear_off_keeps_the_moved_session :: proc(t: ^testing.T) {
	rel: Guard_Release
	app := _guard_app(2, &rel)
	defer _guard_app_free(app, &rel)
	moved := app.clients.local.links[1].sess

	h1, _ := app_hand_off_tab_session(app, 1)
	testing.expect_value(t, h1, u32(11))
	testing.expect(t, len(rel.kept) == 1 && rel.kept[0] == moved, "handed over, still running")
	testing.expect(t, app.mux.panes[1].session == nil, "no pointer to the released session")
	app_request_close_tabs(app, 1)
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect_value(t, len(rel.killed), 0)

	h0, _ := app_hand_off_tab_session(app, 0)
	testing.expect_value(t, h0, u32(10))
	testing.expect(t, app.mux.panes[0].session != nil, "the last tab keeps showing it")
	testing.expect_value(t, len(rel.kept), 1)
}
