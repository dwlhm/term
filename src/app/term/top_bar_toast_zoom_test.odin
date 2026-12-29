package term

// The attention toast and the Zoom Pill in the running app: real tabs, sessions, layout and
// gui, a GPU backend that only hands out handles.

import "core:encoding/base64"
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
import chrome_splits "../../../packages/splits"
import core_terminal "../../../packages/vt"
import extension "../../../packages/vt/extension"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

@(private = "file")
DEVICE := contract.Gpu_Device(uintptr(0x1A0))
@(private = "file")
QUEUE := contract.Gpu_Queue(uintptr(0x1A1))
@(private = "file")
WINDOW :: [2]f32{1000, 700}
@(private = "file")
RED :: gui.Color(0xF38BA8FF)
@(private = "file")
YELLOW :: gui.Color(0xF9E2AFFF)
@(private = "file")
BLUE :: gui.Color(0x89B4FAFF)

@(private = "file")
Fixture :: struct {
	app:      ^Term_App,
	sessions: [dynamic]^sess_feat.Terminal_Session,
	saved:    Saved_Backend,
}

@(private = "file")
_setup :: proc(t: ^testing.T, f: ^Fixture, allocator := context.allocator) {
	f.saved = _save_backend()
	_bind_fake()
	f.app = new(Term_App)
	app := f.app
	app.running, app.window_visible, app.role = true, true, .Primary
	app.window.pixel_ratio = 1
	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	mux_feat.multiplexer_init(&app.mux, {
		release = proc(_: rawptr, _: ^sess_feat.Terminal_Session, _: bool) {}, // f.sessions owns them
	})
	sess_feat.session_registry_init(&app.session_reg)
	layout_init(&app.layout)
	app.layout.screen_w, app.layout.screen_h = WINDOW.x, WINDOW.y
	command_center_init(&app.cmd_center)
	_, km_ok := term_keymap_init(&app.km, .Mac)
	testing.expect(t, km_ok, "keymap")
	_test_view(&app.composer)
	testing.expect(t, gui_host_init(&app.gui, DEVICE, QUEUE, .BGRA8_Unorm, WINDOW, 1, allocator), "gui")
	overview_init(&app.overview, allocator)
	app.gui.overview = &app.overview
	app.gui.peek = &app.peek
	app.gui.layout = &app.layout
	app.gui.tabs = &app.tabs_mgr
	app.gui.mux = &app.mux
	app.gui.quit = &app.quit
	app.gui.takeover = &app.takeover
	app.gui.cmd_center = &app.cmd_center
	app.gui.term_km = &app.km
	app.gui.snapshots = &app.composer.snapshots
}

@(private = "file")
_teardown :: proc(f: ^Fixture) {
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
_add_pane :: proc(f: ^Fixture, process: string) -> (pane_id: u32, sess: ^sess_feat.Terminal_Session) {
	sess = sess_feat.session_create({cols = 80, rows = 24}, 0, {})
	hl.session_set_info(sess, 10, 10, process, "/src/term")
	append(&f.sessions, sess)
	return mux_feat.multiplexer_add_terminal_pane(&f.app.mux, sess), sess
}

@(private = "file")
_add_tab :: proc(f: ^Fixture, title: string) -> (tab_id: u32, sess: ^sess_feat.Terminal_Session) {
	pane_id: u32
	pane_id, sess = _add_pane(f, "zsh")
	idx: int
	tab_id, idx = tabs_feat.tabs_manager_create_tab(&f.app.tabs_mgr, title, pane_id)
	_ = tabs_feat.tabs_manager_set_custom_title(&f.app.tabs_mgr, idx, title) // the shell does not rename it
	return
}

@(private = "file")
_active :: proc(f: ^Fixture) -> ^tabs_feat.Tab_Entry {
	_, tab := tabs_feat.tabs_manager_get_active(&f.app.tabs_mgr)
	return tab
}

// _add_split puts a new pane in the active tab, beside its active one.
@(private = "file")
_add_split :: proc(f: ^Fixture, process: string) -> (pane_id: u32, sess: ^sess_feat.Terminal_Session) {
	pane_id, sess = _add_pane(f, process)
	tab := _active(f)
	leaf := chrome_splits.split_tree_find_leaf(tab.split_tree, tab.active_pane_id)
	_, _ = chrome_splits.split_node_split(leaf, .Horizontal, 0.5, pane_id, f.app.tabs_mgr.allocator)
	app_sync_layout_and_winsize(f.app, false)
	return
}

// _run frames the app as its loop does, until it rests (advancing simulated time across wakes).
// It never invalidates the gui itself, so what changed on screen was noticed by the host.
@(private = "file")
_run :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	for _ in 0 ..< 64 {
		app_gui_frame(f.app)
		acted := app_run_gui_actions(f.app)
		wait := app_gui_wait_ms(f.app)
		// Caret blink wakes every 600ms; only step through fast animation wakes (< 100ms).
		if !acted && (wait < 0 || wait >= 100) do return
		if !acted && wait > 0 {
			f.app.start_time = time.time_add(f.app.start_time, -time.Duration(wait) * time.Millisecond)
		}
	}
	testing.expect(t, false, "the gui comes to rest", loc = loc)
}

@(private = "file")
_text_on_screen :: proc(f: ^Fixture, text: string) -> (found: gui.Cmd, ok: bool) {
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Text && c.text == text do return c, true
	return {}, false
}

@(private = "file")
_expect_text :: proc(t: ^testing.T, f: ^Fixture, text: string, shown: bool, loc := #caller_location) {
	_, ok := _text_on_screen(f, text)
	testing.expectf(t, ok == shown, "%q on screen: %v, want %v", text, ok, shown, loc = loc)
}

@(private = "file")
_click :: proc(t: ^testing.T, f: ^Fixture, text: string, loc := #caller_location) {
	c, found := _text_on_screen(f, text)
	if !testing.expectf(t, found, "%q is not on screen", text, loc = loc) do return
	x, y := c.rect.x + c.rect.w / 2, c.rect.y + c.rect.h / 2
	_ = _send(&f.app.gui, _motion(x, y))
	_run(t, f, loc)
	testing.expect(t, _send(&f.app.gui, _button(true, x, y)), "the gui takes the press", loc = loc)
	_run(t, f, loc)
	testing.expect(t, _send(&f.app.gui, _button(false, x, y)), "and its release", loc = loc)
	_run(t, f, loc)
}

@(private = "file")
_has_border :: proc(f: ^Fixture, color: gui.Color) -> (rect: gui.Layout_Rect, ok: bool) {
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Border && c.color == color do return c.rect, true
	return {}, false
}

// ----------------------------------------------------------------------------
// Toast
// ----------------------------------------------------------------------------

@(test)
test_toast_follows_the_most_urgent_waiting_tab :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	here_id, on_screen := _add_tab(&f, "here")
	first_id, first := _add_tab(&f, "first")
	second_id, second := _add_tab(&f, "second")
	third_id, third := _add_tab(&f, "third")
	// Put the active tab in its own group so waiting tabs are off-group (not in the active tab strip).
	main_g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "MAIN", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, here_id, main_g, true)
	_ = first_id
	_ = third_id
	app_select_tab(f.app, 0)

	// The tab on screen never waits.
	on_screen.program_status.state = .Error
	_run(t, &f)
	_expect_text(t, &f, "Open", false)

	first.notify_unread = 3
	_run(t, &f)
	_expect_text(t, &f, "first", true)
	status, _ := _text_on_screen(&f, "unread")
	testing.expect_value(t, status.color, BLUE)
	rect, rim := _has_border(&f, 0x89B4FA38)
	testing.expect(t, rim, "blue rim")
	pill := f.app.gui.pill.pill_rect
	testing.expect(t, rect.x > pill.x + pill.w, "toast sits to the right of the left pills")
	testing.expect_value(t, rect.y + rect.h / 2, pill.y + pill.h / 2)
	_expect_text(t, &f, "+1", false)

	second.program_status.state = .Blocked
	_run(t, &f)
	_expect_text(t, &f, "second", true)
	_expect_text(t, &f, "first", false)
	_expect_text(t, &f, "+1", true) // one per tab, not one per notification
	status, _ = _text_on_screen(&f, "needs you")
	testing.expect_value(t, status.color, YELLOW)
	_, rim = _has_border(&f, 0xF9E2AF38)
	testing.expect(t, rim, "yellow rim")

	// Of two failed tabs the first one shows, with its group.
	third.program_status.state = .Error
	second.program_status.state = .Error
	web, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "WEB", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, second_id, web, true)
	_run(t, &f)
	_expect_text(t, &f, "+2", true)
	_expect_text(t, &f, "in WEB", true)
	status, _ = _text_on_screen(&f, "failed")
	testing.expect_value(t, status.color, RED)
	_, rim = _has_border(&f, 0xF38BA842)
	testing.expect(t, rim, "red rim")
	top, _ := attention_tab(&f.app.tabs_mgr, &f.app.mux)
	testing.expect_value(t, top.tab_id, second_id)

	first.notify_unread = 0
	second.program_status = {}
	third.program_status = {}
	_run(t, &f)
	_expect_text(t, &f, "Open", false)
}

@(test)
test_toast_open_selects_its_tab :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	here_id, _ := _add_tab(&f, "here")
	_, _ = _add_tab(&f, "quiet")
	waiting_id, waiting := _add_tab(&f, "waiting")
	g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "MAIN", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, here_id, g, true)
	app_select_tab(f.app, 0)
	waiting.notify_unread = 1
	_run(t, &f)

	_click(t, &f, "Open")
	testing.expect_value(t, _active(&f).id, waiting_id)
	testing.expect_value(t, waiting.notify_unread, u32(0))
	testing.expect(t, !overview_is_open(&f.app.overview))
	_expect_text(t, &f, "Open", false)

	// A tab that closed since the click is not replaced by another one.
	f.app.gui.toast_open_tab = 999
	_run(t, &f)
	testing.expect_value(t, _active(&f).id, waiting_id)
}

@(test)
test_toast_more_opens_the_waiting_tabs :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	here, _ := _add_tab(&f, "here")
	_, one := _add_tab(&f, "one")
	_, two := _add_tab(&f, "two")
	g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "MAIN", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, here, g, true)
	app_select_tab(f.app, 0)
	one.notify_unread, two.notify_unread = 1, 1
	_run(t, &f)

	_click(t, &f, "+1")
	o := &f.app.overview
	if !testing.expect(t, overview_is_open(o), "the Overview opens") do return
	testing.expect_value(t, overview_place(o).level, Overview_Level.Waiting)
	testing.expect_value(t, o.depth, 1)
	testing.expect_value(t, len(o.cards), 2)
	testing.expect_value(t, _active(&f).id, here)
	_expect_text(t, &f, "+1", false) // no toast over the Overview

	// Asked for again it stays; from another place it goes there.
	app_overview_open_waiting(f.app)
	testing.expect(t, overview_is_open(o), "not a toggle")
	overview_close(o)
	app_overview_toggle(f.app, {level = .Groups})
	app_overview_open_waiting(f.app)
	testing.expect_value(t, overview_place(o).level, Overview_Level.Waiting)
	overview_close(o)
	_run(t, &f)
	_expect_text(t, &f, "+1", true)
}

@(test)
test_toast_steps_aside_for_dialogs :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	here_id, _ := _add_tab(&f, "here")
	_, waiting := _add_tab(&f, "waiting")
	g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "WORK", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, here_id, g, true)
	app_select_tab(f.app, 0)
	waiting.program_status.state = .Error
	_run(t, &f)
	_expect_text(t, &f, "waiting", true)

	f.app.takeover.anim.visible = true
	_run(t, &f)
	_expect_text(t, &f, "waiting", false)
	f.app.takeover.anim = {}
	_run(t, &f)
	_expect_text(t, &f, "waiting", true)
}

@(test)
test_toast_more_count_updates_without_overview :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	here_id, _ := _add_tab(&f, "here")
	_, t1 := _add_tab(&f, "one")
	_, t2 := _add_tab(&f, "two")
	_, t3 := _add_tab(&f, "three")
	g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "MAIN", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, here_id, g, true)
	app_select_tab(f.app, 0)

	// Tab 1 fails first -> toast appears with no "+N".
	t1.program_status.state = .Error
	_run(t, &f)
	_expect_text(t, &f, "one", true)
	_expect_text(t, &f, "+1", false)

	// Tab 2 becomes blocked while Tab 1 stays top: gui_host_sync must immediately request a frame.
	t2.program_status.state = .Blocked
	gui_host_sync(&f.app.gui, false)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))
	_run(t, &f)
	_expect_text(t, &f, "one", true)
	_expect_text(t, &f, "+1", true)

	// Tab 3 gets an unread notification: "+1" must immediately advance to "+2".
	t3.notify_unread = 1
	gui_host_sync(&f.app.gui, false)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))
	_run(t, &f)
	_expect_text(t, &f, "+2", true)
}

// ----------------------------------------------------------------------------
// Window states (9p)
// ----------------------------------------------------------------------------

@(private = "file")
_add_popup :: proc(sess: ^sess_feat.Terminal_Session, id: u16, title: string) {
	encoded, _ := base64.encode(transmute([]u8)title, allocator = context.temp_allocator)
	core_terminal.terminal_feed_string(&sess.term, fmt.tprintf("\x1b]8400;3;%d;20;6;0;0;0;5;0;0;%s\x1b\\", id, encoded))
	core_terminal.terminal_surface_find(&sess.term, id).visible = true
}

@(private = "file")
_resize :: proc(t: ^testing.T, f: ^Fixture, width: f32) {
	f.app.layout.screen_w = width
	gui_host_resize(&f.app.gui, {width, WINDOW.y}, 1)
	_run(t, f)
}

@(private = "file")
_notify :: proc(f: ^Fixture, sess: ^sess_feat.Terminal_Session, title, body: string) {
	n: extension.Terminal_Notification
	n.title_len = copy(n.title_buf[:], title)
	n.body_len = copy(n.body_buf[:], body)
	hl.model_notify(sess, n)
	app_see_active_tab(f.app)
}

@(private = "file")
_pass_time :: proc(f: ^Fixture, d: time.Duration) {
	f.app.start_time = time.time_add(f.app.start_time, -d)
}

@(test)
test_top_bar_fit_order :: proc(t: ^testing.T) {
	pill := gui.Layout_Rect{8, 8, 200, 30} // 100 of it is the title
	fit := top_bar_fit(1000, pill, 100, 200, 120, 70)
	testing.expect_value(t, fit, Top_Bar_Fit{toast_max_w = 1000 - 8 - 78 - 8 - 200 - 8})

	// 8 + 200 + 8 + 200 + 8 + 70 + 8 is the last width with the whole toast.
	testing.expect(t, !top_bar_fit(502, pill, 100, 200, 120, 70).compact)
	testing.expect_value(t, top_bar_fit(501, pill, 100, 200, 120, 70), Top_Bar_Fit{compact = true, toast_max_w = 199})
	// And 80 less the last one with the whole title.
	testing.expect_value(t, top_bar_fit(422, pill, 100, 200, 120, 70), Top_Bar_Fit{compact = true, toast_max_w = 120})
	testing.expect_value(t, top_bar_fit(412, pill, 100, 200, 120, 70), Top_Bar_Fit{compact = true, max_title_w = 90, toast_max_w = 120})
	testing.expect_value(t, top_bar_fit(100, pill, 100, 200, 120, 70).max_title_w, TOP_BAR_TITLE_MIN)

	// Without a toast or chips their gaps do not count either.
	testing.expect_value(t, top_bar_fit(216, pill, 100, 0, 0, 0).max_title_w, 0)
	testing.expect_value(t, top_bar_fit(206, pill, 100, 0, 0, 0).max_title_w, 90)
	testing.expect_value(t, top_bar_fit(294, pill, 100, 0, 0, 70).max_title_w, 0)
	testing.expect(t, !top_bar_fit(206, pill, 100, 0, 0, 0).compact)
}

@(test)
test_narrow_window_gives_way_in_order :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	title :: "a rather long tab title"
	_, here := _add_tab(&f, title)
	waiting_id, waiting := _add_tab(&f, "claude")
	web, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "WEB", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, waiting_id, web, true)
	for name, i in ([?]string{"htop", "lazygit", "logs"}) do _add_popup(here, u16(i + 1), name)
	app_select_tab(f.app, 0)
	waiting.program_status.state = .Blocked
	_run(t, &f)
	h := &f.app.gui

	// Popups are always unified in one compact stack pill; as width shrinks, toast drops
	// context & Open monotonically while never colliding with the popup stack.
	saw_full, saw_compact := false, false
	for width := WINDOW.x; width >= 540; width -= 20 {
		_resize(t, &f, width)
		_, open := _text_on_screen(&f, "Open")
		_, group := _text_on_screen(&f, "in WEB")
		testing.expectf(t, open == group, "at %v Open and the group go together", width)
		if open do saw_full = true
		else do saw_compact = true
		_expect_text(t, &f, "claude", true)
		_expect_text(t, &f, "needs you", true)
		_expect_text(t, &f, "H", true) // unified popup stack avatar
		avatar, _ := _text_on_screen(&f, "H")
		testing.expectf(t, h.toast_right <= avatar.rect.x, "at %v the toast ends before the popup stack", width)
	}
	testing.expect(t, saw_full && saw_compact, "both full and compact toast states reached")

	// The compact toast still goes to its tab when clicked.
	_click(t, &f, "claude")
	testing.expect_value(t, _active(&f).id, waiting_id)
}

@(test)
test_unfocused_window_dims_all_but_the_toast :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	here_id, here := _add_tab(&f, "here")
	_, waiting := _add_tab(&f, "vite")
	api, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "api", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, here_id, api, true)
	_add_popup(here, 1, "htop")
	app_select_tab(f.app, 0)
	waiting.program_status.state = .Error
	f.app.window_focused = true
	f.app.gui.window_focused = &f.app.window_focused

	check :: proc(t: ^testing.T, f: ^Fixture, want: f32, loc := #caller_location) {
		_run(t, f, loc)
		for text in ([?]string{"API", "here", "H"}) {
			c, ok := _text_on_screen(f, text)
			testing.expectf(t, ok && c.opacity == want, "%q has opacity %v, want %v", text, c.opacity, want, loc = loc)
		}
		for text in ([?]string{"vite", "failed", "Open"}) {
			c, ok := _text_on_screen(f, text)
			testing.expectf(t, ok && c.opacity == 1, "%q of the toast has opacity %v", text, c.opacity, loc = loc)
		}
		for c in gui.commands(&f.app.gui.ui) {
			if c.kind == .Rect && c.rect == f.app.gui.pill.pill_rect do testing.expect_value(t, c.opacity, 1, loc = loc)
		}
	}
	check(t, &f, 1)
	f.app.window_focused = false
	gui_host_sync(&f.app.gui, false)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))
	check(t, &f, UNFOCUSED_OPACITY)
	f.app.window_focused = true
	check(t, &f, 1)
}

@(test)
test_notification_of_the_tab_on_screen :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, here := _add_tab(&f, "here")
	_, other := _add_tab(&f, "other")
	app_select_tab(f.app, 0)
	_run(t, &f)

	_notify(&f, here, "cargo build", "Finished in 41.2s")
	testing.expect_value(t, here.notify_unread, u32(0))
	gui_host_sync(&f.app.gui, false)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))
	_run(t, &f)
	_expect_text(t, &f, "cargo build", true)
	body, _ := _text_on_screen(&f, "Finished in 41.2s")
	testing.expect_value(t, body.color, gui.Color(0xBAC2DEFF))
	_expect_text(t, &f, "\uf0a2", true)
	_expect_text(t, &f, "Open", false)
	for rim in ([?]gui.Color{0x89B4FA38, 0xF9E2AF38, 0xF38BA842}) {
		_, coloured := _has_border(&f, rim)
		testing.expect(t, !coloured, "a neutral rim")
	}

	// It sleeps until the end instead of polling.
	wait := app_gui_wait_ms(f.app)
	testing.expectf(t, wait > 1000 && wait <= 5000, "one wake at the end, not in %v ms", wait)
	_pass_time(&f, 3 * time.Second)
	_run(t, &f)
	_expect_text(t, &f, "cargo build", true)
	_pass_time(&f, 2 * time.Second)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))
	_run(t, &f)
	_expect_text(t, &f, "cargo build", false)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(-1))

	// Without a title the tab's stands in, as with OSC 9. A new one replaces the last.
	_notify(&f, here, "", "first")
	_run(t, &f)
	_expect_text(t, &f, "first", true)
	_notify(&f, here, "", "second")
	_run(t, &f)
	_expect_text(t, &f, "first", false)
	_expect_text(t, &f, "second", true)
	titles := 0
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Text && c.text == "here" do titles += 1
	testing.expect_value(t, titles, 2) // pill and toast

	// A click ends it and goes nowhere.
	_click(t, &f, "second")
	_expect_text(t, &f, "second", false)
	testing.expect_value(t, tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, _active(&f).id), 0)

	// An empty one shows nothing; one from an off-group tab waits in the toast slot.
	_notify(&f, here, "", "")
	_run(t, &f)
	_expect_text(t, &f, "\uf0a2", false)
	g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "OTHER", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, f.app.tabs_mgr.entries[1].id, g, true)
	_notify(&f, other, "elsewhere", "")
	_run(t, &f)
	_expect_text(t, &f, "elsewhere", false)
	_expect_text(t, &f, "unread", true)
}

@(test)
test_notification_yields_to_a_waiting_tab :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	here_id, here := _add_tab(&f, "here")
	_, other := _add_tab(&f, "other")
	g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "MAIN", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, here_id, g, true)
	app_select_tab(f.app, 0)
	_notify(&f, here, "cargo build", "done")
	_run(t, &f)
	_expect_text(t, &f, "cargo build", true)

	for state in ([?]extension.Program_State{.Blocked, .Error}) {
		other.program_status.state = state
		_run(t, &f)
		_expect_text(t, &f, "cargo build", false)
		_expect_text(t, &f, "Open", true)
	}
	other.program_status = {}
	_run(t, &f)
	_expect_text(t, &f, "cargo build", true) // its time is not over

	other.program_status.state = .Blocked
	_run(t, &f)
	_pass_time(&f, TAB_NOTICE_TIME)
	other.program_status = {}
	_run(t, &f)
	_expect_text(t, &f, "cargo build", false)

	// It belongs to its tab.
	_notify(&f, here, "cargo test", "")
	app_select_tab(f.app, 1)
	_run(t, &f)
	_expect_text(t, &f, "cargo test", false)
}

@(test)
test_long_notification_is_cut_before_the_tab_title :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, here := _add_tab(&f, "a rather long tab title")
	_add_popup(here, 1, "htop")
	app_select_tab(f.app, 0)
	_run(t, &f)
	whole_title := f.app.gui.pill.title_text_rect.w
	_notify(&f, here, "cargo", strings.repeat("é", 400, context.temp_allocator))
	_resize(t, &f, 500)
	testing.expect_value(t, f.app.gui.pill.title_text_rect.w, whole_title)
	letter, stacked := _text_on_screen(&f, "H")
	testing.expect(t, stacked && f.app.gui.toast_right <= letter.rect.x, "it ends before the chips")
	testing.expect_value(t, f.app.gui.notice.body_len, TAB_NOTICE_BODY_BYTES)
}

// ----------------------------------------------------------------------------
// Zoom Pill
// ----------------------------------------------------------------------------

@(test)
test_zoom_pill_shows_all_panes_again :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, _ = _add_tab(&f, "here")
	app_select_tab(f.app, 0)
	first := _active(&f).active_pane_id

	// Alone in its tab, a zoomed pane hides nothing.
	app_execute_action(f.app, .Pane_Toggle_Zoom)
	_run(t, &f)
	_expect_text(t, &f, "Show All", false)
	app_execute_action(f.app, .Pane_Toggle_Zoom)

	second, _ := _add_split(&f, "vim")
	_run(t, &f)
	_expect_text(t, &f, "Show All", false)

	app_execute_action(f.app, .Pane_Toggle_Zoom)
	_run(t, &f)
	testing.expect_value(t, f.app.mux.zoomed_pane_id, first)
	_expect_text(t, &f, "1 of 2 panes", true)
	buf: [64]u8
	path_buf: [3]keymap.Scope
	shortcut := term_action_label(&f.app.km, .Pane_Toggle_Zoom, term_focus_path(false, &path_buf), TERM_HOST_PLATFORM, buf[:])
	testing.expect(t, shortcut != "", "zoom has a shortcut")
	_expect_text(t, &f, shortcut, true)

	// The focus can be on a pane behind the zoomed one: Show All still shows all.
	app_cycle_tab_pane(f.app, true)
	testing.expect_value(t, f.app.mux.focused_pane_id, second)
	_click(t, &f, "Show All")
	testing.expect_value(t, f.app.mux.zoomed_pane_id, u32(0))
	for id in ([?]u32{first, second}) {
		testing.expect(t, mux_feat.multiplexer_get_pane(&f.app.mux, id).rect[2] > 0, "each pane has its place")
	}
	_expect_text(t, &f, "Show All", false)
}

@(test)
test_zoom_pill_is_only_for_the_tab_on_screen :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, _ = _add_tab(&f, "here")
	_, _ = _add_tab(&f, "other")
	app_select_tab(f.app, 0)
	_, _ = _add_split(&f, "vim")
	app_execute_action(f.app, .Pane_Toggle_Zoom)
	_run(t, &f)
	_expect_text(t, &f, "Show All", true)

	app_select_tab(f.app, 1)
	_run(t, &f)
	_expect_text(t, &f, "Show All", false)
	app_select_tab(f.app, 0)
	app_overview_toggle(f.app, {level = .Tabs})
	_run(t, &f)
	_expect_text(t, &f, "Show All", false)
}

@(test)
test_zoom_pill_goes_to_the_urgent_hidden_pane :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, zoomed := _add_tab(&f, "here")
	app_select_tab(f.app, 0)
	first := _active(&f).active_pane_id
	_, blocked := _add_split(&f, "claude")
	failed_id, failed := _add_split(&f, "vite")
	app_execute_action(f.app, .Pane_Toggle_Zoom)

	// Neither the pane on screen nor a plain notification is urgent.
	zoomed.program_status.state = .Error
	blocked.notify_unread = 1
	_run(t, &f)
	_expect_text(t, &f, "1 of 3 panes", true)
	// "failed" is on the pane's own status pill, not on the Zoom Pill.
	count, _ := _text_on_screen(&f, "1 of 3 panes")
	failures := 0
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind != .Text || c.text != "failed" do continue
		failures += 1
		testing.expect(t, c.rect.y + c.rect.h < count.rect.y, "above the Zoom Pill")
	}
	testing.expect_value(t, failures, 1)
	_expect_text(t, &f, "zsh", false)
	_expect_text(t, &f, "claude", false)
	_expect_text(t, &f, "vite", false)
	_expect_text(t, &f, "unread", false)
	zoomed.program_status = {}
	_run(t, &f)
	_expect_text(t, &f, "failed", false)

	blocked.program_status.state = .Blocked
	_run(t, &f)
	_expect_text(t, &f, "claude", true)
	_expect_text(t, &f, "needs you", true)

	failed.program_status.state = .Error
	_run(t, &f)
	_expect_text(t, &f, "claude", false)
	_expect_text(t, &f, "failed", true)

	_click(t, &f, "vite")
	testing.expect_value(t, f.app.mux.zoomed_pane_id, failed_id)
	testing.expect_value(t, f.app.mux.focused_pane_id, failed_id)
	testing.expect_value(t, _active(&f).active_pane_id, failed_id)
	testing.expect(t, mux_feat.multiplexer_get_pane(&f.app.mux, failed_id).rect[2] > 0, "it is on screen")
	testing.expect_value(t, mux_feat.multiplexer_get_pane(&f.app.mux, first).rect, [4]f32{})

	// A pane that closed since the click changes nothing.
	app_zoom_to_pane(f.app, 999)
	testing.expect_value(t, f.app.mux.zoomed_pane_id, failed_id)
}

@(test)
test_toast_and_zoom_pill_do_not_allocate :: proc(t: ^testing.T) {
	heap, temp: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	mem.tracking_allocator_init(&temp, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&heap)
	defer mem.tracking_allocator_destroy(&temp)

	f: Fixture
	_setup(t, &f, mem.tracking_allocator(&heap))
	defer _teardown(&f)
	here_id, _ := _add_tab(&f, "here")
	_, one := _add_tab(&f, "one")
	_, two := _add_tab(&f, "two")
	g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "MAIN", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, here_id, g, true)
	app_select_tab(f.app, 0)
	_, hidden := _add_split(&f, "vite")
	app_execute_action(f.app, .Pane_Toggle_Zoom)
	one.program_status.state, two.program_status.state, hidden.program_status.state = .Error, .Blocked, .Error
	_run(t, &f)
	_expect_text(t, &f, "+1", true)
	_expect_text(t, &f, "vite", true)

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
test_dropped_notifications_show_in_toast_and_attention :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, here := _add_tab(&f, "here")
	_, other := _add_tab(&f, "other")
	app_select_tab(f.app, 0)

	// Active tab: notification + dropped count shows "(+968 dropped)" and clears dropped_unread.
	hl.model_effects_dropped(here, 968)
	_notify(&f, here, "cargo", "done")
	testing.expect_value(t, here.dropped_unread, u32(0))
	testing.expect_value(t, hl.model_dropped_effects(here), 968)
	_run(t, &f)
	_expect_text(t, &f, "cargo", true)
	_expect_text(t, &f, "done (+968 dropped)", true)

	// Active tab: dropped effects alone (no kept notification) show a dedicated dropped toast.
	hl.model_effects_dropped(here, 5)
	app_see_active_tab(f.app)
	testing.expect_value(t, here.dropped_unread, u32(0))
	_run(t, &f)
	_expect_text(t, &f, "5 notifications dropped", true)

	// Background off-group tab: dropped effects mark the tab as needing attention (Unread).
	g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "BG", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, f.app.tabs_mgr.entries[1].id, g, true)
	hl.model_effects_dropped(other, 3)
	top, ok := attention_tab(&f.app.tabs_mgr, &f.app.mux)
	testing.expect(t, ok && top.idx == 1 && top.status == .Unread, "background dropped effects trigger attention")
}
