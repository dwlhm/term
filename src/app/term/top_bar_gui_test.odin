package term

// Top bar navigation tests (Option A + Unified Single Popup Pill + Ghost Flat Global Zone):
// group switching, active-group tab strip, off-group toast suppression, floating popovers
// for Popups and Background Sessions, and zero steady-state allocations.

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"
import contract "../../../packages/composer/backend"
import layer "../../../packages/composer/layer"
import "../../../packages/gui"
import hl "../../../packages/headless"
import keymap "../../../packages/keymap"
import proto "../../../packages/session_wire"
import "vendor:sdl3"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

@(private = "file")
TB_DEVICE := contract.Gpu_Device(uintptr(0x1D0))
@(private = "file")
TB_QUEUE := contract.Gpu_Queue(uintptr(0x1D1))
@(private = "file")
TB_WIN :: [2]f32{1280, 720}

@(private = "file")
TB_Fixture :: struct {
	app:      ^Term_App,
	sessions: [dynamic]^sess_feat.Terminal_Session,
	saved:    Saved_Backend,
}

@(private = "file")
_tb_setup :: proc(t: ^testing.T, f: ^TB_Fixture, allocator := context.allocator) {
	f.saved = _save_backend()
	_bind_fake()
	f.app = new(Term_App)
	app := f.app
	app.running, app.window_visible, app.role = true, true, .Primary
	app.window.pixel_ratio = 1
	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	mux_feat.multiplexer_init(&app.mux, {
		release = proc(_: rawptr, _: ^sess_feat.Terminal_Session, _: bool) {},
	})
	sess_feat.session_registry_init(&app.session_reg)
	layout_init(&app.layout)
	app.layout.screen_w, app.layout.screen_h = TB_WIN.x, TB_WIN.y
	command_center_init(&app.cmd_center)
	_, km_ok := term_keymap_init(&app.km, .Mac)
	testing.expect(t, km_ok, "keymap")
	_test_view(&app.composer)
	testing.expect(t, gui_host_init(&app.gui, TB_DEVICE, TB_QUEUE, .BGRA8_Unorm, TB_WIN, 1, allocator), "gui")
	overview_init(&app.overview, allocator)
	app.gui.overview = &app.overview
	app.gui.peek = &app.peek
	app.gui.layout = &app.layout
	app.gui.tabs = &app.tabs_mgr
	app.gui.mux = &app.mux
	app.gui.session_reg = &app.session_reg
	app.gui.quit = &app.quit
	app.gui.takeover = &app.takeover
	app.gui.cmd_center = &app.cmd_center
	app.gui.term_km = &app.km
	app.gui.snapshots = &app.composer.snapshots
}

@(private = "file")
_tb_teardown :: proc(f: ^TB_Fixture) {
	app := f.app
	layer.layer_pool_destroy(&app.composer.pipe.layer_pool)
	gui_host_destroy(&app.gui)
	overview_destroy(&app.overview)
	command_center_destroy(&app.cmd_center)
	keymap.keymap_destroy(&app.km)
	sess_feat.session_registry_destroy(&app.session_reg)
	tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	delete(app.mux.panes)
	for sess in f.sessions do sess_feat.session_destroy(sess)
	delete(f.sessions)
	free(app)
	_restore_backend(f.saved)
}

@(private = "file")
_tb_add_tab :: proc(f: ^TB_Fixture, title: string, group_id: u32 = 0) -> (tab_id: u32, sess: ^sess_feat.Terminal_Session) {
	sess = sess_feat.session_create({cols = 80, rows = 24}, 0, {})
	hl.session_set_info(sess, 10, 10, "zsh", "/src/term")
	append(&f.sessions, sess)
	pane_id := mux_feat.multiplexer_add_terminal_pane(&f.app.mux, sess)
	idx: int
	tab_id, idx = tabs_feat.tabs_manager_create_tab(&f.app.tabs_mgr, title, pane_id)
	_ = tabs_feat.tabs_manager_set_custom_title(&f.app.tabs_mgr, idx, title)
	if group_id != 0 do _ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, tab_id, group_id, true)
	return
}

@(private = "file")
_tb_run :: proc(t: ^testing.T, f: ^TB_Fixture, loc := #caller_location) {
	for _ in 0 ..< 64 {
		app_gui_frame(f.app)
		acted := app_run_gui_actions(f.app)
		wait := app_gui_wait_ms(f.app)
		if !acted && gui_rests(f.app, wait) do return
		if !acted && wait > 0 {
			f.app.start_time = time.time_add(f.app.start_time, -time.Duration(wait) * time.Millisecond)
		}
	}
	testing.expect(t, false, "gui comes to rest", loc = loc)
}

@(private = "file")
_tb_find_text :: proc(f: ^TB_Fixture, text: string) -> (cmd: gui.Cmd, ok: bool) {
	for c in gui.commands(&f.app.gui.ui) do if _cmd_shows(c, text) do return c, true
	return {}, false
}

@(private = "file")
_tb_click_rect :: proc(t: ^testing.T, f: ^TB_Fixture, r: gui.Layout_Rect, loc := #caller_location) {
	x, y := r.x + r.w / 2, r.y + r.h / 2
	_ = _send(&f.app.gui, _motion(x, y))
	_tb_run(t, f, loc)
	testing.expect(t, _send(&f.app.gui, _button(true, x, y)), "gui takes press", loc = loc)
	_tb_run(t, f, loc)
	testing.expect(t, _send(&f.app.gui, _button(false, x, y)), "gui takes release", loc = loc)
	_tb_run(t, f, loc)
}

@(private = "file")
_tb_click_text :: proc(t: ^testing.T, f: ^TB_Fixture, text: string, loc := #caller_location) {
	c, ok := _tb_find_text(f, text)
	if !testing.expectf(t, ok, "%q is on screen", text, loc = loc) do return
	_tb_click_rect(t, f, c.rect, loc)
}

@(test)
test_top_bar_group_switcher_and_active_group_tab_strip :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	term_g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "term", .Named)
	api_g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "api", .Named)

	t_nvim, _ := _tb_add_tab(&f, "nvim", term_g)
	t_build, build_s := _tb_add_tab(&f, "build", term_g)
	t_srv, _ := _tb_add_tab(&f, "server", api_g)
	t_mig, mig_s := _tb_add_tab(&f, "migrate", api_g)
	t_scratch, _ := _tb_add_tab(&f, "scratch", 0)
	_ = t_nvim

	app_select_tab(f.app, tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, t_nvim))
	build_s.program_status.state = .Error
	mig_s.program_status.state = .Error
	_tb_run(t, &f)

	// The active group term keeps its name as typed, like api & General in the group switcher;
	// Tab strip shows term's tabs only (nvim, build) and NOT api's server.
	_, has_term := _tb_find_text(&f, "term")
	_, has_api := _tb_find_text(&f, "api")
	_, has_general := _tb_find_text(&f, "General")
	_, has_nvim := _tb_find_text(&f, "nvim")
	_, has_build := _tb_find_text(&f, "build")
	_, has_srv := _tb_find_text(&f, "server")
	testing.expect(t, has_term && has_api && has_general, "group switcher shows active group, inactive group, and General")
	testing.expect(t, has_nvim && has_build && !has_srv, "tab strip scopes strictly to active group")

	// Same-group failed tab (build) is NOT in toast, while off-group failed tab (migrate) IS in toast.
	_, has_mig := _tb_find_text(&f, "migrate")
	_, has_open := _tb_find_text(&f, "Open")
	testing.expect(t, has_mig && has_open, "off-group failed tab triggers attention toast")

	// Clicking inactive tab in strip switches directly to it.
	_tb_click_text(t, &f, "build")
	_, act := tabs_feat.tabs_manager_get_active(&f.app.tabs_mgr)
	testing.expect_value(t, act.id, t_build)

	// Clicking inactive group "api" switches to API's tab and clears the now-visible migrate toast!
	_tb_click_text(t, &f, "api")
	_, act = tabs_feat.tabs_manager_get_active(&f.app.tabs_mgr)
	testing.expect(t, act.id == t_srv || act.id == t_mig, "switched into API group")
	_, has_srv = _tb_find_text(&f, "server")
	testing.expect(t, has_srv, "API tab strip now shows server")

	// Clicking "General" switches to ungrouped scratch tab.
	_tb_click_text(t, &f, "General")
	_, act = tabs_feat.tabs_manager_get_active(&f.app.tabs_mgr)
	testing.expect_value(t, act.id, t_scratch)

	// Clicking the group "term" switches back; clicking it again, now active, opens Group List Overview.
	_tb_click_text(t, &f, "term")
	_, act = tabs_feat.tabs_manager_get_active(&f.app.tabs_mgr)
	testing.expect_value(t, act.group_id, term_g)
	testing.expect(t, !overview_is_open(&f.app.overview), "switching groups does not open Overview")
	_tb_click_text(t, &f, "term")
	testing.expect(t, overview_is_open(&f.app.overview), "clicking the active group toggles Overview")
}

@(test)
test_top_bar_zero_groups_keeps_tabs_in_second_pill :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	_, _ = _tb_add_tab(&f, "zsh")
	app_select_tab(f.app, 0)
	_tb_run(t, &f)

	// Pill 1 (traffic-light pill) holds General; Pill 2 (strictly right of Pill 1) holds tab "zsh".
	gen_cmd, has_gen := _tb_find_text(&f, "General")
	tab_cmd, has_tab := _tb_find_text(&f, "zsh")
	testing.expect(t, has_gen && has_tab, "both General (Pill 1) and zsh (Pill 2) are shown at 0 groups")
	pill1 := f.app.gui.pill.pill_rect
	testing.expect(t, gen_cmd.rect.x >= pill1.x && gen_cmd.rect.x + gen_cmd.rect.w <= pill1.x + pill1.w, "General sits inside Pill 1")
	testing.expect(t, tab_cmd.rect.x > pill1.x + pill1.w, "tab zsh always sits in Pill 2, never inside Pill 1")
}

@(test)
test_top_bar_same_group_tab_suppresses_redundant_toast :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	_, _ = _tb_add_tab(&f, "first")
	_, second_s := _tb_add_tab(&f, "second")
	app_select_tab(f.app, 0)
	second_s.program_status.state = .Error
	_tb_run(t, &f)

	// Both tabs are in the same ungrouped tab strip -> inline "failed" on tab, NO toast "Open".
	_, has_failed := _tb_find_text(&f, "failed")
	_, has_open := _tb_find_text(&f, "Open")
	testing.expect(t, has_failed, "inactive tab shows inline failed status")
	testing.expect(t, !has_open, "no redundant toast for a tab visible in the active strip")
}

@(test)
test_top_bar_ghost_flat_global_bg_popover_and_esc :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	_, _ = _tb_add_tab(&f, "shell")
	app_select_tab(f.app, 0)
	_tb_run(t, &f)

	// With 0 background sessions, no BG count is shown.
	_, has_count := _tb_find_text(&f, "2")
	testing.expect(t, !has_count, "BG button hidden when 0 sessions")

	// Register 2 background sessions, one blocked (Needs_You).
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {
		id = 11, state = .Running, title = "cargo watch", cwd = "/src/api", elapsed_s = 180,
	}, "", false)
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {
		id = 12, state = .Blocked, title = "deploy-staging", process = "helix", cwd = "/src/web", elapsed_s = 45,
	}, "", false)
	gui_host_sync(&f.app.gui, false)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))
	_tb_run(t, &f)

	_, has_count = _tb_find_text(&f, "2")
	_, has_waiting := _tb_find_text(&f, "1 waiting")
	testing.expect(t, has_count && has_waiting, "Ghost Flat BG button shows count and urgent waiting status")

	// Clicking BG button opens floating Background Sessions Popover.
	_tb_click_text(t, &f, "2")
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.Background)
	_, has_cargo := _tb_find_text(&f, "cargo watch")
	_, has_deploy := _tb_find_text(&f, "deploy-staging")
	_, has_ov := _tb_find_text(&f, "Overview")
	testing.expect(t, has_cargo && has_deploy && has_ov, "BG popover lists sessions and Overview link")
	letter, has_letter := _tb_find_text(&f, "H")
	deploy, _ := _tb_find_text(&f, "deploy-staging")
	testing.expect(t, has_letter && letter.rect.x < deploy.rect.x, "a row starts with its program's letter")

	// Plain Esc dismisses the popover cleanly.
	esc := sdl3.Event{type = .KEY_DOWN}
	esc.key.key = sdl3.K_ESCAPE // gitleaks:allow (sdl3 key code)
	testing.expect(t, gui_host_event(&f.app.gui, &esc, false), "Esc closes popover")
	_tb_run(t, &f)
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.None)

	// Re-open and click Overview -> opens Background Sessions Overview.
	_tb_click_text(t, &f, "2")
	_tb_click_text(t, &f, "Overview")
	testing.expect(t, overview_is_open(&f.app.overview), "Overview opens from BG popover")
	testing.expect_value(t, overview_place(&f.app.overview).level, Overview_Level.Background)
}

@(test)
test_top_bar_bg_popover_text_is_readable_and_fits :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)
	_, _ = _tb_add_tab(&f, "shell")
	app_select_tab(f.app, 0)
	LONG :: "a session name that is far too long for any row of this list to hold"
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {
		id = 11, state = .Blocked, title = LONG, cwd = "/src/a-folder-name-that-is-also-far-too-long-for-its-row", elapsed_s = 180,
	}, "", false)
	gui_host_sync(&f.app.gui, false)
	_tb_run(t, &f)
	_tb_click_text(t, &f, "1")

	name, folder: gui.Cmd
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind != .Text do continue
		if strings.has_prefix(c.text, "a session") do name = c
		if strings.has_prefix(c.text, "a-folder") do folder = c
	}
	status, has_status := _tb_find_text(&f, "needs you")
	peek, has_peek := _tb_find_text(&f, "Peek")
	if !testing.expect(t, len(name.text) > 0 && len(folder.text) > 0 && has_status && has_peek, "the row is shown") do return
	testing.expect_value(t, name.font_size, TOP_BAR_NAME_FONT)
	for c in ([]gui.Cmd{folder, status, peek}) do testing.expect_value(t, c.font_size, TOP_BAR_META_FONT)
	testing.expect(t, strings.has_suffix(name.text, "…") && strings.has_suffix(folder.text, "…"), "long text ends in an ellipsis")
	testing.expect(t, name.rect.x + name.rect.w <= status.rect.x, "the name stays clear of the status")
	testing.expect(t, status.rect.x + status.rect.w <= peek.rect.x, "the status stays clear of the buttons")
	testing.expect(t, folder.rect.x + folder.rect.w <= peek.rect.x, "the folder stays clear of the buttons")
}

@(test)
test_top_bar_bg_popover_spins_for_programs_at_work_only :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)
	_, _ = _tb_add_tab(&f, "shell")
	app_select_tab(f.app, 0)
	apply :: proc(f: ^TB_Fixture, working: bool) {
		_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {id = 11, state = .Running, working = working, title = "notes", process = "nvim"}, "", false)
		gui_host_sync(&f.app.gui, false)
	}
	// spins: below the bar, where the list is; the fixture's tab may spin in the bar.
	spins :: proc(f: ^TB_Fixture) -> bool {
		for c in gui.commands(&f.app.gui.ui) do if c.kind == .Border && c.border_dash != {} && c.rotation != 0 && c.rect.y > TOP_BAR_HEIGHT do return true
		return false
	}
	apply(&f, false)
	_tb_run(t, &f)
	_tb_click_text(t, &f, "1")
	_, listed := _tb_find_text(&f, "notes")
	testing.expect(t, listed && !spins(&f), "an editor left open shows no spinner")

	apply(&f, true)
	app_gui_frame(f.app)
	testing.expect(t, spins(&f), "the open list notices that it works")
	apply(&f, false)
	_tb_run(t, &f)
	testing.expect(t, !spins(&f), "and that it stopped")
}

@(test)
test_top_bar_bg_popover_multiselect_kill_and_remote_exclusion :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	_, _ = _tb_add_tab(&f, "shell")
	app_select_tab(f.app, 0)

	// With only a remote peer session, Select mode is hidden (cannot kill remote sessions).
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {
		id = 99, state = .Running, title = "peer-job", cwd = "/srv/peer", elapsed_s = 12,
	}, "box", false)
	gui_host_sync(&f.app.gui, false)
	_tb_run(t, &f)
	_tb_click_text(t, &f, "1")
	_, has_sel_remote_only := _tb_find_text(&f, "Select")
	testing.expect(t, !has_sel_remote_only, "Select hidden when only remote peer sessions exist")

	// Add 3 local background sessions alongside the remote peer session.
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {
		id = 11, state = .Running, title = "cargo watch", cwd = "/src/api", elapsed_s = 180,
	}, "", false)
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {
		id = 12, state = .Blocked, title = "deploy-staging", cwd = "/src/web", elapsed_s = 45,
	}, "", false)
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {
		id = 13, state = .Prompt, title = "pg-worker", cwd = "/srv/pg", elapsed_s = 300,
	}, "", false)
	gui_host_sync(&f.app.gui, false)
	_tb_run(t, &f)

	// Enter Select mode in the Background Sessions popover.
	_tb_click_text(t, &f, "Select")
	testing.expect(t, f.app.gui.top_bar_bg_sel.active, "Select mode active")
	_, has_prompt := _tb_find_text(&f, "Select to kill")
	_, has_remote_lbl := _tb_find_text(&f, "remote")
	_, has_kill_disabled := _tb_find_text(&f, "Kill Selected")
	testing.expect(t, has_prompt && has_remote_lbl && has_kill_disabled, "Select mode header, remote tag, and footer shown")

	// Toggle two local sessions individually.
	_tb_click_text(t, &f, "cargo watch")
	_tb_click_text(t, &f, "pg-worker")
	testing.expect_value(t, f.app.gui.top_bar_bg_sel.count, 2)
	_, has_2_sel := _tb_find_text(&f, "2 selected")
	_, has_kill_2 := _tb_find_text(&f, "Kill 2 Selected")
	testing.expect(t, has_2_sel && has_kill_2, "header and footer reflect 2 selected sessions")

	// Clicking All selects all 3 local sessions (excluding remote peer 99), and switches button to None.
	_tb_click_text(t, &f, "All")
	testing.expect_value(t, f.app.gui.top_bar_bg_sel.count, 3)
	_, has_none := _tb_find_text(&f, "None")
	_, has_kill_3 := _tb_find_text(&f, "Kill 3 Selected")
	testing.expect(t, has_none && has_kill_3, "All selects only local sessions and flips to None")

	// Clicking None clears selection.
	_tb_click_text(t, &f, "None")
	testing.expect_value(t, f.app.gui.top_bar_bg_sel.count, 0)

	// Esc exits Select mode first (keeping popover open); second Esc closes popover.
	_tb_click_text(t, &f, "cargo watch")
	esc := sdl3.Event{type = .KEY_DOWN}
	esc.key.key = sdl3.K_ESCAPE // gitleaks:allow (sdl3 key code)
	testing.expect(t, gui_host_event(&f.app.gui, &esc, false), "first Esc leaves Select mode")
	_tb_run(t, &f)
	testing.expect(t, !f.app.gui.top_bar_bg_sel.active, "Select mode exited")
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.Background)

	testing.expect(t, gui_host_event(&f.app.gui, &esc, false), "second Esc closes popover")
	_tb_run(t, &f)
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.None)

	// Re-open, select 2 sessions, and click "Kill 2 Selected" -> opens one confirmation dialog for both.
	_tb_click_text(t, &f, "4")
	_tb_click_text(t, &f, "Select")
	_tb_click_text(t, &f, "cargo watch")
	_tb_click_text(t, &f, "pg-worker")
	_tb_click_text(t, &f, "Kill 2 Selected")

	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.None)
	testing.expect(t, !f.app.gui.top_bar_bg_sel.active, "Select mode reset after triggering kill")
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Asking)
	testing.expect_value(t, f.app.quit.kind, End_Kind.Kill_Session)
	testing.expect_value(t, f.app.quit.count, 2)
	title, _ := end_dialog_words(&f.app.quit)
	testing.expect_value(t, title, "Kill Background Sessions?")
	_, has_dlg_btn := _tb_find_text(&f, "Kill 2")
	testing.expect(t, has_dlg_btn, "confirmation dialog primary button shows Kill 2")

	// Cancel keeps sessions intact and returns to Idle.
	quit_dialog_handle_key(f.app, sdl3.K_ESCAPE)
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Idle)
	testing.expect(t, sess_feat.session_registry_find(&f.app.session_reg, 11, "") != nil, "cancel keeps session 11")
	testing.expect(t, sess_feat.session_registry_find(&f.app.session_reg, 13, "") != nil, "cancel keeps session 13")

	// Boundary: deduplication and unknown/remote ID filtering in app_request_kill_sessions.
	bad_ids := [?]u32{0, 99, 999, 12, 12}
	app_request_kill_sessions(f.app, bad_ids[:])
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Asking)
	testing.expect_value(t, f.app.quit.count, 1)
	testing.expect_value(t, f.app.quit.candidates[0].id, u32(12))
	quit_dialog_handle_key(f.app, sdl3.K_ESCAPE)
}

@(private = "file")
_tb_wheel :: proc(x, y, dx, dy: f32) -> sdl3.Event {
	ev := sdl3.Event{type = .MOUSE_WHEEL}
	ev.wheel.mouse_x = x
	ev.wheel.mouse_y = y
	ev.wheel.x = dx
	ev.wheel.y = dy
	return ev
}

@(private = "file")
_tb_find_overflow_badge :: proc(f: ^TB_Fixture, inside: gui.Layout_Rect) -> (cmd: gui.Cmd, ok: bool) {
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind != .Text || len(c.text) < 2 || c.text[0] != '+' do continue
		if c.text[1] < '0' || c.text[1] > '9' do continue
		cx := c.rect.x + c.rect.w * 0.5
		if cx >= inside.x && cx <= inside.x + inside.w do return c, true
	}
	return {}, false
}

@(test)
test_top_bar_group_pill_overflow_scroll_and_auto_reveal :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	last_tab_id: u32
	for i in 0 ..< 10 {
		nbuf, tbuf: [24]u8
		gname := fmt.bprintf(nbuf[:], "project-%d", i)
		tname := fmt.bprintf(tbuf[:], "shell-%d", i)
		gid, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, gname, .Named)
		tid, _ := _tb_add_tab(&f, tname, gid)
		last_tab_id = tid
	}
	app_select_tab(f.app, 0)
	_tb_run(t, &f)

	pill1 := f.app.gui.pill.pill_rect
	testing.expect(t, pill1.w < 600, "Pill 1 stays bounded when many groups overflow")
	badge, has_badge := _tb_find_overflow_badge(&f, pill1)
	testing.expect(t, has_badge, "Pill 1 shows +N overflow badge")
	testing.expect_value(t, f.app.gui.top_bar_scroll.group_scroll_x, f32(0))

	// Wheel scrolling over Pill 1 viewport advances group_scroll_x (vertical wheel & horizontal swipe).
	vx := pill1.x + TRAFFIC_LIGHTS_END_X + 40
	vy := pill1.y + pill1.h * 0.5
	_ = _send(&f.app.gui, _motion(vx, vy))
	_tb_run(t, &f)
	testing.expect(t, _send(&f.app.gui, _tb_wheel(vx, vy, 0, -3)), "Pill 1 takes vertical wheel")
	_tb_run(t, &f)
	after_v := f.app.gui.top_bar_scroll.group_scroll_x
	testing.expect(t, after_v > 0, "vertical wheel scrolls Pill 1 horizontally")

	testing.expect(t, _send(&f.app.gui, _tb_wheel(vx, vy, 2, 0)), "Pill 1 takes horizontal swipe")
	_tb_run(t, &f)
	testing.expect(t, f.app.gui.top_bar_scroll.group_scroll_x > after_v, "horizontal swipe continues scrolling Pill 1")

	// Switching to an off-screen group auto-scrolls it into view.
	f.app.gui.top_bar_scroll.group_scroll_x = 0
	app_select_tab(f.app, tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, last_tab_id))
	_tb_run(t, &f)
	testing.expect(t, f.app.gui.top_bar_scroll.group_scroll_x > 0, "selecting last group auto-scrolls Pill 1")

	// Clicking Pill 1 +N badge opens Group Overview.
	badge, has_badge = _tb_find_overflow_badge(&f, pill1)
	testing.expect(t, has_badge, "Pill 1 +N badge stays pinned after scroll")
	_tb_click_rect(t, &f, badge.rect)
	testing.expect(t, overview_is_open(&f.app.overview), "clicking Pill 1 +N badge opens Overview")
}

@(test)
test_top_bar_tab_strip_overflow_scroll_auto_reveal_and_toast :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	last_tab_id: u32
	var_last_sess: ^sess_feat.Terminal_Session
	for i in 0 ..< 14 {
		tbuf: [32]u8
		tname := fmt.bprintf(tbuf[:], "worker-service-%d", i)
		tid, s := _tb_add_tab(&f, tname, 0)
		last_tab_id = tid
		var_last_sess = s
	}
	var_last_sess.program_status.state = .Error
	app_select_tab(f.app, 0)
	_tb_run(t, &f)

	strip := f.app.gui.top_bar_res.tab_strip_rect
	testing.expect(t, strip.w > 0 && strip.x + strip.w < f.app.gui.top_bar_res.global_left_x, "Pill 2 stays clear of global zone")
	badge, has_badge := _tb_find_overflow_badge(&f, strip)
	testing.expect(t, has_badge, "Pill 2 shows +N overflow badge when many tabs overflow")

	// Last tab is scrolled out of view -> Attention Toast is NOT suppressed for it!
	_, has_toast_tab := _tb_find_text(&f, "worker-service-13")
	_, has_open := _tb_find_text(&f, "Open")
	testing.expect(t, has_toast_tab && has_open, "scrolled-off failed tab triggers Attention Toast")

	// Wheel scrolling over Pill 2 advances tab_scroll_x.
	vx := strip.x + 60
	vy := strip.y + strip.h * 0.5
	_ = _send(&f.app.gui, _motion(vx, vy))
	_tb_run(t, &f)
	testing.expect(t, _send(&f.app.gui, _tb_wheel(vx, vy, 0, -3)), "Pill 2 takes wheel scroll")
	_tb_run(t, &f)
	testing.expect(t, f.app.gui.top_bar_scroll.tab_scroll_x > 0, "wheel scrolls Pill 2 horizontally")

	// Selecting the off-screen last tab auto-scrolls it into view.
	f.app.gui.top_bar_scroll.tab_scroll_x = 0
	app_select_tab(f.app, tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, last_tab_id))
	_tb_run(t, &f)
	testing.expect(t, f.app.gui.top_bar_scroll.tab_scroll_x > 0, "selecting last tab auto-scrolls Pill 2")

	// Clicking Pill 2 +N badge opens Tab List Overview.
	strip = f.app.gui.top_bar_res.tab_strip_rect
	badge, has_badge = _tb_find_overflow_badge(&f, strip)
	testing.expect(t, has_badge, "Pill 2 +N badge stays pinned after scroll")
	if has_badge do _tb_click_rect(t, &f, badge.rect)
	if testing.expect(t, overview_is_open(&f.app.overview), "clicking Pill 2 +N badge opens Overview") {
		testing.expect_value(t, overview_place(&f.app.overview).level, Overview_Level.Tabs)
	}
}

@(test)
test_top_bar_stays_consistent_and_live_in_overview_and_dialogs :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	term_g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "term", .Named)
	api_g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "api", .Named)
	t_nvim, _ := _tb_add_tab(&f, "nvim", term_g)
	t_build, _ := _tb_add_tab(&f, "build", term_g)
	t_srv, srv_s := _tb_add_tab(&f, "server", api_g)
	srv_s.program_status.state = .Error
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {
		id = 31, state = .Running, title = "redis", cwd = "/srv/redis", elapsed_s = 60,
	}, "", false)
	app_select_tab(f.app, tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, t_nvim))
	_tb_run(t, &f)

	// Open Overview: top bar MUST keep Pill 1 (Groups) + Pill 2 (Tabs) + Popup Pill + Global Zone,
	// never reverting to the legacy single Identity Pill, and suppress Attention Toast.
	app_execute_action(f.app, .Tab_Overview_Toggle)
	_tb_run(t, &f)
	testing.expect(t, overview_is_open(&f.app.overview), "Overview is open")

	pill1 := f.app.gui.top_bar_res.left_pill_rect
	strip := f.app.gui.top_bar_res.tab_strip_rect
	testing.expect(t, pill1.w > 0 && strip.w > 0 && strip.x > pill1.x + pill1.w, "Pill 1 and Pill 2 both stay rendered in Overview")
	_, has_api := _tb_find_text(&f, "api")
	_, has_build := _tb_find_text(&f, "build")
	_, has_np := _tb_find_text(&f, "New Popup")
	testing.expect(t, has_api && has_build && has_np, "Group switcher, Tab strip, and Popup pill stay visible in Overview")
	testing.expect_value(t, f.app.gui.toast_right, f32(0))

	// Clicking a tab in Pill 2 while Overview is open selects it and closes Overview.
	build_cmd, _ := _tb_find_text(&f, "build")
	_tb_click_rect(t, &f, build_cmd.rect)
	testing.expect(t, !overview_is_open(&f.app.overview), "clicking Pill 2 tab closes Overview")
	_, act := tabs_feat.tabs_manager_get_active(&f.app.tabs_mgr)
	testing.expect_value(t, act.id, t_build)

	// Re-open Overview and click the ALREADY-ACTIVE tab in Pill 2 -> returns to that tab (closes Overview).
	app_execute_action(f.app, .Tab_Overview_Toggle)
	_tb_run(t, &f)
	build_cmd, _ = _tb_find_text(&f, "build")
	_tb_click_rect(t, &f, build_cmd.rect)
	testing.expect(t, !overview_is_open(&f.app.overview), "clicking active tab in Pill 2 closes Overview")

	// Re-open Overview and click inactive group "api" in Pill 1 -> switches group and closes Overview.
	app_execute_action(f.app, .Tab_Overview_Toggle)
	_tb_run(t, &f)
	// Find "api" in the top bar (y < TOP_BAR_HEIGHT), not the Overview card below.
	api_bar_cmd: gui.Cmd
	found_api_bar := false
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind == .Text && c.text == "api" && c.rect.y < TOP_BAR_HEIGHT {
			api_bar_cmd = c
			found_api_bar = true
			break
		}
	}
	if testing.expect(t, found_api_bar, "api group sits in Pill 1 during Overview") {
		_tb_click_rect(t, &f, api_bar_cmd.rect)
		testing.expect(t, !overview_is_open(&f.app.overview), "clicking Pill 1 group closes Overview")
		_, act = tabs_feat.tabs_manager_get_active(&f.app.tabs_mgr)
		testing.expect_value(t, act.id, t_srv)
	}

	// Re-open Overview and click BG button ("1") in Ghost Flat Global Zone -> opens BG popover.
	app_execute_action(f.app, .Tab_Overview_Toggle)
	_tb_run(t, &f)
	bg_cmd: gui.Cmd
	found_bg := false
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind == .Text && c.text == "1" && c.rect.y < TOP_BAR_HEIGHT && c.rect.x > f.app.gui.top_bar_res.global_left_x {
			bg_cmd = c
			found_bg = true
			break
		}
	}
	if testing.expect(t, found_bg, "BG button sits in Ghost Flat Global Zone during Overview") {
		_tb_click_rect(t, &f, bg_cmd.rect)
		testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.Background)
	}
	app_execute_action(f.app, .Tab_Overview_Toggle)
	_tb_run(t, &f)

	// Open a modal confirmation dialog: top bar STILL keeps Pill 1 + Pill 2 (no revert to legacy pill).
	app_request_kill_session(f.app, 31)
	_tb_run(t, &f)
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Asking)
	testing.expect(t, f.app.gui.top_bar_res.tab_strip_rect.w > 0, "Pill 2 stays rendered behind modal dialog")
	quit_dialog_handle_key(f.app, sdl3.K_ESCAPE)
}

@(test)
test_top_bar_zero_allocations_steady_state :: proc(t: ^testing.T) {
	heap, temp: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	mem.tracking_allocator_init(&temp, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&heap)
	defer mem.tracking_allocator_destroy(&temp)

	f: TB_Fixture
	_tb_setup(t, &f, mem.tracking_allocator(&heap))
	defer _tb_teardown(&f)

	g1, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "TERM", .Named)
	g2, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "API", .Named)
	for i in 0 ..< 8 {
		nbuf: [24]u8
		_, _ = tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, fmt.bprintf(nbuf[:], "extra-%d", i), .Named)
	}
	_, _ = _tb_add_tab(&f, "nvim", g1)
	_, s2 := _tb_add_tab(&f, "build", g1)
	for i in 0 ..< 10 {
		tbuf: [24]u8
		_, _ = _tb_add_tab(&f, fmt.bprintf(tbuf[:], "task-%d", i), g1)
	}
	_, s3 := _tb_add_tab(&f, "migrate", g2)
	_, _ = _tb_add_tab(&f, "scratch", 0)
	s2.term.progress = {state = .Normal, value = 64}
	s3.program_status.state = .Error
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {
		id = 21, state = proto.Session_State.Running, title = "postgres", cwd = "/srv/pg", elapsed_s = 3600,
	}, "", false)
	app_select_tab(f.app, 0)
	_tb_run(t, &f)

	context.allocator = mem.tracking_allocator(&heap)
	context.temp_allocator = mem.tracking_allocator(&temp)
	for _ in 0 ..< 8 {
		gui.invalidate(&f.app.gui.ui)
		app_gui_frame(f.app)
	}
	heap_before, temp_before := heap.total_allocation_count, temp.total_allocation_count
	for _ in 0 ..< 64 {
		gui.invalidate(&f.app.gui.ui)
		app_gui_frame(f.app)
	}
	testing.expect_value(t, heap.total_allocation_count, heap_before)
	testing.expect_value(t, temp.total_allocation_count, temp_before)
}

@(test)
test_top_bar_tab_icon_follows_the_program :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	_, sess := _tb_add_tab(&f, "work")
	app_select_tab(f.app, 0)
	_tb_run(t, &f)

	// The picture in the tab strip, if any.
	strip_image :: proc(f: ^TB_Fixture) -> (cmd: gui.Cmd, ok: bool) {
		strip := f.app.gui.top_bar_res.tab_strip_rect
		for c in gui.commands(&f.app.gui.ui) {
			if c.kind == .Image && c.rect.x >= strip.x && c.rect.x < strip.x + strip.w && c.rect.y < TOP_BAR_HEIGHT do return c, true
		}
		return {}, false
	}
	builtin_key :: proc(kind: Builtin_Icon_Kind) -> u64 {return ICON_KEY_BIT | (BUILTIN_ICON_KEY_BASE + u64(kind))}

	// A shell has the prompt icon, left of the title.
	icon, _ := strip_image(&f)
	title, _ := _tb_find_text(&f, "work")
	testing.expect_value(t, icon.image.key, builtin_key(.Shell))
	testing.expect(t, icon.rect.x + icon.rect.w < title.rect.x, "the icon comes before the title")

	// Another program asks for a frame by itself, and brings its own icon or letter.
	hl.session_set_info(sess, 10, 11, "helix", "/src/term")
	gui_host_sync(&f.app.gui, false)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))
	_tb_run(t, &f)
	letter, has_letter := _tb_find_text(&f, "H")
	icon, _ = strip_image(&f)
	testing.expect(t, has_letter && letter.kind == .Image && icon == letter, "a program without an icon shows its letter as one")

	hl.session_set_info(sess, 10, 12, "nvim", "/src/term")
	_tb_run(t, &f)
	_, has_letter = _tb_find_text(&f, "N")
	icon, _ = strip_image(&f)
	testing.expect_value(t, icon.image.key, builtin_key(.Neovim))
	testing.expect(t, !has_letter, "and no letter")
}

@(test)
test_top_bar_active_group_slides :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)
	for name in ([?]string{"one", "two"}) {
		gid, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, name, .Named)
		_, _ = _tb_add_tab(&f, name, gid)
	}
	two := len(f.app.tabs_mgr.entries) - 1
	app_select_tab(f.app, two - 1)
	_tb_run(t, &f)
	slide := &f.app.gui.top_bar_scroll.group_slide
	start := slide.pos
	testing.expect(t, !slide.moving, "the first active group is simply there")

	app_select_tab(f.app, two)
	last := start.x
	frames := 0
	for frames < 120 {
		app_gui_frame(f.app)
		_ = app_run_gui_actions(f.app)
		if !slide.moving && slide.pos.x != start.x do break
		testing.expect(t, slide.pos.x >= last, "it only moves towards the new group")
		last = slide.pos.x
		wait := app_gui_wait_ms(f.app)
		testing.expect(t, wait >= 0 && wait <= 16, "a moving fill asks for the next frame")
		f.app.start_time = time.time_add(f.app.start_time, -16 * time.Millisecond)
		frames += 1
	}
	testing.expectf(t, frames >= 8 && frames <= 40, "slid for %d frames", frames)
	_tb_run(t, &f)

	// At rest the fill is exactly behind the new item, and nothing keeps the gui awake.
	label, _ := _tb_find_text(&f, "two")
	vp_x := label.rect.x - slide.pos.x
	first, _ := _tb_find_text(&f, "one")
	testing.expect(t, abs((first.rect.x - start.x) - vp_x) < 1, "the fill sits the same way behind both items")
}

@(test)
test_top_bar_active_tab_slides_within_its_group :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)
	gid, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "web", .Named)
	other, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "api", .Named)
	_, _ = _tb_add_tab(&f, "first", gid)
	_, _ = _tb_add_tab(&f, "second", gid)
	_, _ = _tb_add_tab(&f, "elsewhere", other)
	_, _ = _tb_add_tab(&f, "far", other)
	n := len(f.app.tabs_mgr.entries)
	first, second, far := n - 4, n - 3, n - 1

	app_select_tab(f.app, first)
	_tb_run(t, &f)
	slide := &f.app.gui.top_bar_scroll.tab_slide
	start := slide.pos.x

	// The fill is drawn where the slide is, half way too.
	fill_at :: proc(f: ^TB_Fixture, x: f32) -> bool {
		strip := f.app.gui.top_bar_res.tab_strip_rect
		bg := term_color(term_palette().surface_raised)
		for c in gui.commands(&f.app.gui.ui) {
			if c.kind == .Rect && c.color == bg && c.radius == 14 && abs(c.rect.x - strip.x - 3 - x) < 1 do return true
		}
		return false
	}
	testing.expect(t, fill_at(&f, start), "the active tab has its fill")

	app_select_tab(f.app, second)
	app_gui_frame(f.app)
	testing.expect(t, slide.moving, "another tab of the group slides")
	f.app.start_time = time.time_add(f.app.start_time, -48 * time.Millisecond)
	app_gui_frame(f.app)
	between := slide.pos.x
	testing.expect(t, slide.moving && between > start, "it is on its way")
	testing.expect(t, fill_at(&f, between), "and drawn there")
	_tb_run(t, &f)
	testing.expect(t, !slide.moving && slide.pos.x > between, "it arrives and rests")
	testing.expect(t, fill_at(&f, slide.pos.x), "behind the new tab")

	// Another group fills the strip with other tabs: nothing to slide from.
	app_select_tab(f.app, far)
	app_gui_frame(f.app)
	testing.expect(t, !slide.moving, "another group's tab has its fill at once")
	testing.expect(t, fill_at(&f, slide.pos.x), "behind that tab")
}

@(test)
test_active_slide_follows_a_resize_at_once :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)
	ui := &f.app.gui.ui
	RED, BLUE :: gui.Color(0xFF0000FF), gui.Color(0x0000FFFF)

	s: Active_Slide
	active_slide_step(&s, ui, 0, 1, 10, 50, RED)
	active_slide_step(&s, ui, 0, 1, 30, 70, RED)
	testing.expect_value(t, s.pos, [2]f32{30, 70})
	testing.expect(t, !s.moving, "the same item does not slide")

	active_slide_step(&s, ui, 0, 2, 130, 40, BLUE)
	testing.expect(t, s.moving, "another group does")
	testing.expect_value(t, s.pos, [2]f32{30, 70})
	testing.expect_value(t, s.color, RED)
	testing.expect_value(t, active_slide_mix(RED, BLUE, 0.5), gui.Color(0x800080FF))
}

@(test)
test_top_bar_tab_status_follows_its_title :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)
	_, sess := _tb_add_tab(&f, "ab")
	_, _ = _tb_add_tab(&f, "next")
	sess.program_status.state = .Working
	app_select_tab(f.app, 1)
	_tb_run(t, &f)

	title, _ := _tb_find_text(&f, "ab")
	next: gui.Cmd // the next tab's icon
	spinner: gui.Cmd
	for c in gui.commands(&f.app.gui.ui) {
		if c.rect.y >= TOP_BAR_HEIGHT do continue
		if c.kind == .Border && c.border_dash != {} && c.rect.w < 12 do spinner = c
		if c.kind == .Image && c.rect.x > title.rect.x && next.kind != .Image do next = c
	}
	testing.expect(t, spinner.rect.w > 0 && next.rect.w > 0, "the spinner and the next tab show")
	before := spinner.rect.x - (title.rect.x + title.rect.w)
	after := next.rect.x - (spinner.rect.x + spinner.rect.w)
	testing.expectf(t, before > 0 && before < 24, "right after its title: %v px", before)
	testing.expectf(t, after > before, "closer to its own title (%v px) than to the next tab's (%v px)", before, after)
}

@(test)
test_top_bar_spinner_is_on_the_tabs_at_work :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)
	_, editor := _tb_add_tab(&f, "editor")
	_, busy := _tb_add_tab(&f, "busy")
	_, percent := _tb_add_tab(&f, "percent")
	hl.session_set_info(editor, 10, 11, "nvim", "/src/term")
	editor.term.parser.in_alt_screen = true
	app_select_tab(f.app, 1)
	_tb_run(t, &f)

	// The spinners between the start of a title and the start of the next tab's.
	spinners :: proc(f: ^TB_Fixture, title, next: string) -> (n: int) {
		from, _ := _tb_find_text(f, title)
		to, has_next := _tb_find_text(f, next)
		strip := f.app.gui.top_bar_res.tab_strip_rect
		end := to.rect.x if has_next else strip.x + strip.w
		for c in gui.commands(&f.app.gui.ui) {
			if c.kind == .Border && c.border_dash != {} && c.rect.y < TOP_BAR_HEIGHT && c.rect.x > from.rect.x && c.rect.x < end do n += 1
		}
		return
	}
	testing.expect_value(t, spinners(&f, "editor", ""), 0)

	// Each starts to work on its own; the gui notices without being told.
	busy.program_status.state = .Working // progress would also move a bar on its pane, without end
	percent.term.progress = {state = .Normal, value = 64}
	gui_host_sync(&f.app.gui, false)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))
	_tb_run(t, &f)
	testing.expect_value(t, spinners(&f, "editor", "busy"), 0) // open, but at rest
	testing.expect_value(t, spinners(&f, "busy", "percent"), 1) // the active tab too
	testing.expect_value(t, spinners(&f, "percent", ""), 1)
	_, has_pct := _tb_find_text(&f, "64%")
	testing.expect(t, has_pct, "with its percentage")

	busy.program_status, percent.term.progress = {}, {}
	_tb_run(t, &f)
	testing.expect_value(t, spinners(&f, "editor", ""), 0)
}

@(test)
test_top_bar_tab_hover_names_the_session :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	LONG :: "term / build / macOS / a title far too long for one tab in the strip"
	_, sess := _tb_add_tab(&f, LONG)
	_, _ = _tb_add_tab(&f, "plain")
	f.app.clients.local.links[0] = {state = .Attached, id = 12, sess = sess}
	f.app.gui.clients = &f.app.clients
	app_select_tab(f.app, 0)
	_tb_run(t, &f)
	HINT :: LONG + " · session 12"
	_, shown := _tb_find_text(&f, HINT)
	testing.expect(t, !shown, "no hint before the pointer is on the tab")

	strip := f.app.gui.top_bar_res.tab_strip_rect
	_ = _send(&f.app.gui, _motion(strip.x + 40, strip.y + strip.h / 2))
	_tb_run(t, &f)
	_, shown = _tb_find_text(&f, HINT)
	testing.expect(t, shown, "the hint has the whole title and the session id")
}

@(test)
test_top_bar_groups_use_the_room_tabs_leave :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	// Four groups are wider than the group pill's fixed share, but one short tab leaves room.
	for name in ([?]string{"frontend", "backend", "infra", "docs"}) {
		gid, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, name, .Named)
		_, _ = _tb_add_tab(&f, name, gid)
	}
	app_select_tab(f.app, 0)
	_tb_run(t, &f)
	_, overflows := _tb_find_overflow_badge(&f, f.app.gui.pill.pill_rect)
	testing.expect(t, !overflows, "all groups show while the strip is short")
}

@(test)
test_top_bar_tab_close_button_works :: proc(t: ^testing.T) {
	f: TB_Fixture
	_tb_setup(t, &f)
	defer _tb_teardown(&f)

	_, _ = _tb_add_tab(&f, "alpha")
	t2, _ := _tb_add_tab(&f, "beta")
	app_select_tab(f.app, 0)
	_tb_run(t, &f)
	testing.expect_value(t, len(f.app.tabs_mgr.entries), 2)

	// Hover the second tab so its inline × close button appears.
	beta_cmd, found_beta := _tb_find_text(&f, "beta")
	testing.expect(t, found_beta, "beta tab rendered")
	if !found_beta do return
	gui.input_mouse_move(&f.app.gui.ui, beta_cmd.rect.x + beta_cmd.rect.w * 0.5, beta_cmd.rect.y + beta_cmd.rect.h * 0.5)
	_tb_run(t, &f)

	x_cmd, found_x := _tb_find_text(&f, "×")
	testing.expect(t, found_x, "hovering tab reveals inline × close button")
	if !found_x do return

	// Move pointer directly onto ×: the button must stay mounted and hoverable,
	// and clicking it must trigger close for tab beta (not unmount on hover).
	cx := x_cmd.rect.x + x_cmd.rect.w * 0.5
	cy := x_cmd.rect.y + x_cmd.rect.h * 0.5
	gui.input_mouse_move(&f.app.gui.ui, cx, cy)
	_tb_run(t, &f)
	_, still_x := _tb_find_text(&f, "×")
	testing.expect(t, still_x, "× close button stays mounted while pointer hovers it")

	gui.input_mouse_button(&f.app.gui.ui, true)
	app_gui_frame(f.app)
	gui.input_mouse_button(&f.app.gui.ui, false)
	app_gui_frame(f.app)
	testing.expect_value(t, f.app.gui.top_bar_res.close_tab_id, t2)
	testing.expect_value(t, f.app.gui.top_bar_res.select_tab_id, u32(0))

	// Running app_run_gui_actions dispatches the close and leaves 1 tab (no × on single tab).
	testing.expect(t, app_run_gui_actions(f.app), "close action dispatched")
	_tb_run(t, &f)
	testing.expect_value(t, len(f.app.tabs_mgr.entries), 1)
	alpha_cmd, found_alpha := _tb_find_text(&f, "alpha")
	if testing.expect(t, found_alpha, "remaining alpha tab rendered") {
		gui.input_mouse_move(&f.app.gui.ui, alpha_cmd.rect.x + alpha_cmd.rect.w * 0.5, alpha_cmd.rect.y + alpha_cmd.rect.h * 0.5)
		_tb_run(t, &f)
		_, has_x := _tb_find_text(&f, "×")
		testing.expect(t, !has_x, "single remaining tab does not show × close button")
	}
}
