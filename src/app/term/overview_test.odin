package term

// The Overview on an app without a window or a core: real tabs, sessions and gui, a GPU
// backend that only hands out handles.

import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"
import "vendor:sdl3"
import composer "../../../packages/composer"
import contract "../../../packages/composer/backend"
import layer "../../../packages/composer/layer"
import "../../../packages/composer/cmd/prim"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import hl "../../../packages/headless"
import keymap "../../../packages/keymap"
import core_terminal "../../../packages/vt"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import snapshot "../../core/render/snapshot"
import tabs_feat "../../features/tabs"

@(private = "file")
DEVICE := contract.Gpu_Device(uintptr(0xE0))
@(private = "file")
QUEUE := contract.Gpu_Queue(uintptr(0xE1))
@(private = "file")
ENCODER := contract.Gpu_CommandEncoder(uintptr(0xE2))
@(private = "file")
VIEW := contract.Gpu_TextureView(uintptr(0xE3))
@(private = "file")
WINDOW :: [2]f32{1000, 700}
@(private = "file")
AREA :: composer.Composer_Rect{0, 0, 1000, 700}

@(private = "file")
Fixture :: struct {
	app:      ^Term_App,
	sessions: [dynamic]^sess_feat.Terminal_Session,
	spawns:   bool, // a new tab gets a session
	terminal: composer.Composer_Layer,
	saved:    Saved_Backend,
}

@(private = "file")
_new_session_named :: proc(f: ^Fixture, process, cwd: string) -> ^sess_feat.Terminal_Session {
	sess := sess_feat.session_create({cols = 80, rows = 24}, 0, {})
	hl.session_set_info(sess, 10, 10, process, cwd)
	append(&f.sessions, sess)
	return sess
}

@(private = "file")
_setup :: proc(t: ^testing.T, f: ^Fixture, allocator := context.allocator) {
	f.saved = _save_backend()
	_bind_fake()
	f.app = new(Term_App)
	app := f.app
	app.running, app.window_visible, app.role = true, true, .Primary
	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	mux_feat.multiplexer_init(&app.mux, {
		user = f,
		spawn = proc(user: rawptr, _: sess_feat.Session_Config) -> ^sess_feat.Terminal_Session {
			f := (^Fixture)(user)
			return _new_session_named(f, "zsh", "/src/new") if f.spawns else nil
		},
		release = proc(_: rawptr, _: ^sess_feat.Terminal_Session, _: bool) {}, // f.sessions owns them
	})
	sess_feat.session_registry_init(&app.session_reg)
	layout_init(&app.layout)
	command_center_init(&app.cmd_center)
	_, km_ok := term_keymap_init(&app.km, .Mac)
	testing.expect(t, km_ok, "keymap")

	_test_view(&app.composer)
	app.composer.snapshots.device = DEVICE
	app.composer.snapshots.next_stamp = 1
	app.composer.snapshots.available = true
	f.terminal = {view = VIEW, width = u32(WINDOW.x), height = u32(WINDOW.y), version = 1}

	testing.expect(t, gui_host_init(&app.gui, DEVICE, QUEUE, .BGRA8_Unorm, WINDOW, 1, allocator), "gui")
	overview_init(&app.overview, allocator)
	app.gui.overview = &app.overview
	app.gui.snapshots = &app.composer.snapshots
}

@(private = "file")
_teardown :: proc(f: ^Fixture) {
	app := f.app
	for &item in app.composer.snapshots.items do snapshot.snapshot_drop(&app.composer.snapshots, item.key)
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

// _add_tab makes a tab of one terminal pane, in group_id unless that is 0.
@(private = "file")
_add_tab :: proc(f: ^Fixture, title: string, group_id: u32 = 0) -> (tab_id: u32, sess: ^sess_feat.Terminal_Session) {
	sess = _new_session_named(f, "claude", "/src/term")
	pane_id := mux_feat.multiplexer_add_terminal_pane(&f.app.mux, sess)
	tab_id, _ = tabs_feat.tabs_manager_create_tab(&f.app.tabs_mgr, title, pane_id)
	if group_id != 0 do _ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, tab_id, group_id, true)
	return
}

@(private = "file")
_add_group :: proc(f: ^Fixture, name: string) -> u32 {
	id, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, name, .Named)
	return id
}

@(private = "file")
_select :: proc(f: ^Fixture, tab_id: u32) {
	_ = tabs_feat.tabs_manager_select_tab(&f.app.tabs_mgr, tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, tab_id))
}

// _run frames the app as its loop does, until it rests.
@(private = "file")
_run :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	for _ in 0 ..< 16 {
		app_gui_frame(f.app)
		if !app_run_gui_actions(f.app) && app_gui_wait_ms(f.app) != 0 do return
	}
	testing.expect(t, false, "the Overview comes to rest", loc = loc)
}

@(private = "file")
_active_tab_id :: proc(f: ^Fixture) -> u32 {
	_, tab := tabs_feat.tabs_manager_get_active(&f.app.tabs_mgr)
	return tab.id if tab != nil else 0
}

@(private = "file")
_open :: proc(t: ^testing.T, f: ^Fixture, root: Overview_Place, loc := #caller_location) {
	app_overview_toggle(f.app, root)
	_run(t, f, loc)
}

@(private = "file")
_press :: proc(t: ^testing.T, f: ^Fixture, key: sdl3.Keycode, scancode: sdl3.Scancode, mod: sdl3.Keymod = {}, loc := #caller_location) {
	testing.expect(t, _send(&f.app.gui, _key(true, key, scancode, mod)), "the Overview takes the key", loc = loc)
	_ = _send(&f.app.gui, _key(false, key, scancode, mod))
	_run(t, f, loc)
}

@(private = "file")
_escape :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	_press(t, f, sdl3.K_ESCAPE, .ESCAPE, loc = loc)
}

@(private = "file")
_enter :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	_press(t, f, sdl3.K_RETURN, .RETURN, loc = loc)
}

@(private = "file")
_type :: proc(t: ^testing.T, f: ^Fixture, text: cstring, loc := #caller_location) {
	testing.expect(t, _send(&f.app.gui, _text(text)), "the Overview takes text", loc = loc)
	_run(t, f, loc)
}

// _click presses the middle of a text on screen.
@(private = "file")
_click :: proc(t: ^testing.T, f: ^Fixture, text: string, loc := #caller_location) {
	rect: gui.Layout_Rect
	found := false
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Text && c.text == text do rect, found = c.rect, true
	if !testing.expectf(t, found, "%q is not on screen", text, loc = loc) do return
	x, y := rect.x + rect.w / 2, rect.y + rect.h / 2
	_ = _send(&f.app.gui, _motion(x, y))
	_run(t, f, loc)
	_ = _send(&f.app.gui, _button(true, x, y))
	_run(t, f, loc)
	_ = _send(&f.app.gui, _button(false, x, y))
	_run(t, f, loc)
}

@(private = "file")
_expect_titles :: proc(t: ^testing.T, f: ^Fixture, want: ..string, loc := #caller_location) {
	o := &f.app.overview
	if !testing.expect_value(t, len(o.cards), len(want), loc) do return
	testing.expect_value(t, len(o.targets), len(want), loc)
	for card, i in o.cards do testing.expect_value(t, card.title, want[i], loc)
}

@(private = "file")
_card :: proc(t: ^testing.T, f: ^Fixture, title: string, loc := #caller_location) -> (card: gui_widgets.Overview_Card, target: Overview_Target) {
	o := &f.app.overview
	for c, i in o.cards do if c.title == title do return c, o.targets[i]
	testing.expectf(t, false, "no card %q", title, loc = loc)
	return
}

@(private = "file")
_do :: proc(t: ^testing.T, f: ^Fixture, action: Overview_Action, loc := #caller_location) {
	f.app.overview.pending = action
	_run(t, f, loc)
}

// ----------------------------------------------------------------------------
// Levels
// ----------------------------------------------------------------------------

@(test)
test_overview_groups_level :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web, api := _add_group(&f, "WEB"), _add_group(&f, "API")
	one, _ := _add_tab(&f, "one", web)
	two, _ := _add_tab(&f, "two", web)
	loose, _ := _add_tab(&f, "loose")
	three, _ := _add_tab(&f, "three", api)
	for id in ([?]u32{two, one, loose, three}) do _select(&f, id)
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {id = 5, state = .Blocked, title = "build"}, "", false)

	testing.expect_value(t, app_overview_home(f.app).level, Overview_Level.Groups)
	app_execute_action(f.app, .Tab_Overview_Toggle)
	_run(t, &f)
	_expect_titles(t, &f, "WEB", "API", "loose", "BACKGROUND", "New Group")
	props := &f.app.overview.props
	testing.expect_value(t, props.esc, gui_widgets.Overview_Hint{"Close Group List", "esc"})
	testing.expect_value(t, props.filter_placeholder, "Filter groups and tabs")
	testing.expect_value(t, len(props.breadcrumbs), 0)

	// A group is a badge over a mosaic with a tile for each tab, shown before or not.
	card, _ := _card(t, &f, "WEB")
	testing.expect_value(t, card.caption, "2 tabs")
	testing.expect(t, card.title_in_badge && card.badge_color != 0)
	testing.expect_value(t, card.preview_tint, card.badge_color & ~gui.Color(0xFF) | 0x24)
	testing.expect_value(t, card.image_count, 2)
	testing.expect(t, card.closable, "a group can be closed")
	card, _ = _card(t, &f, "loose")
	testing.expect(t, !card.title_in_badge && card.preview_tint == 0, "a tab in no group is a plain card")
	card, _ = _card(t, &f, "BACKGROUND")
	testing.expect(t, !card.closable, "the list of sessions cannot")
	testing.expect_value(t, card.status_text, "needs you")
	testing.expect_value(t, card.caption, "1 session")
	testing.expect_value(t, card.image_count, 1)

	// The same shortcut closes it.
	app_execute_action(f.app, .Tab_Overview_Toggle)
	testing.expect(t, !overview_is_open(&f.app.overview), "closed")
}

// The Overview leaves the top bar to Term: its clicks, and its pill on the same background.
@(test)
test_overview_leaves_the_top_bar :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, _ = _add_tab(&f, "one")
	o := &f.app.overview
	testing.expect_value(t, overview_top_bar_bg(o), [4]f32{})
	_open(t, &f, {level = .Tabs})

	backdrop := gui.commands(&f.app.gui.ui)[0].rect
	testing.expect_value(t, backdrop, gui.Layout_Rect{0, TOP_BAR_HEIGHT, WINDOW.x, WINDOW.y - TOP_BAR_HEIGHT})
	testing.expect(t, !_send(&f.app.gui, _button(true, 100, TOP_BAR_HEIGHT / 2)), "a press on the bar is Term's")
	testing.expect(t, !_send(&f.app.gui, _button(false, 100, TOP_BAR_HEIGHT / 2)), "and so is its release")
	_run(t, &f)
	testing.expect(t, _send(&f.app.gui, _motion(100, TOP_BAR_HEIGHT + 1)), "below it the Overview takes over")
	_type(t, &f, "one") // the press on the bar did not take the filter's focus for good
	testing.expect_value(t, string(o.filter[:]), "one")

	// Top bar strip is painted by gui_host over the top bar while the Overview is open.
	f.app.layout.screen_w = WINDOW.x
	f.app.layout.screen_h = WINDOW.y
	f.app.gui.layout = &f.app.layout
	f.app.gui.tabs = &f.app.tabs_mgr
	_run(t, &f)
	strip_count := 0
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind == .Rect && c.rect == (gui.Layout_Rect{0, 0, WINDOW.x, f.app.layout.metrics.top_bar_height}) && c.color == term_window_bg_color() {
			strip_count += 1
		}
	}
	testing.expect_value(t, strip_count, 1)

	// Fullscreen has no fixed bar, so nothing is left free.
	f.app.layout.is_fullscreen = true
	_run(t, &f)
	testing.expect_value(t, gui.commands(&f.app.gui.ui)[0].rect, gui.Layout_Rect{0, 0, WINDOW.x, WINDOW.y})
}

@(test)
test_overview_tabs_level :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	first, _ := _add_tab(&f, "first")
	second, _ := _add_tab(&f, "second")
	_, _ = _add_tab(&f, "never shown")
	_select(&f, second)
	_select(&f, first)

	// ⇧⌘O (app_overview_home) always reaches Overview root (Groups), even with no groups yet.
	testing.expect_value(t, app_overview_home(f.app).level, Overview_Level.Groups)
	// Smart startup: fresh window (0 background sessions, 0 groups) stays on terminal.
	f.app.startup_overview_check = true
	app_startup_overview_check(f.app)
	testing.expect(t, !overview_is_open(&f.app.overview), "fresh startup stays on terminal")
	// Smart startup: with an existing background session, opens Overview Root once.
	_ = sess_feat.session_registry_apply_row(&f.app.session_reg, {id = 99, state = .Running, active = true, title = "vite"}, "", false)
	f.app.startup_overview_check = true
	app_startup_overview_check(f.app)
	testing.expect(t, overview_is_open(&f.app.overview) && overview_place(&f.app.overview).level == .Groups, "opens Overview root when background sessions exist")
	overview_close(&f.app.overview)
	app_startup_overview_check(f.app)
	testing.expect(t, !overview_is_open(&f.app.overview), "startup check runs only once")
	_ = sess_feat.session_registry_remove(&f.app.session_reg, 99, "")

	app_execute_action(f.app, .Tab_List_Toggle)
	_run(t, &f)
	_expect_titles(t, &f, "first", "second", "never shown", "New Tab")
	testing.expect_value(t, len(f.app.overview.props.breadcrumbs), 2)
	testing.expect_value(t, f.app.overview.props.breadcrumbs[0].label, "Groups")
	testing.expect_value(t, f.app.overview.props.breadcrumbs[1].label, "All Tabs")
	testing.expect_value(t, f.app.overview.props.esc.label, "Close Tab List")
	testing.expect_value(t, f.app.overview.props.filter_placeholder, "Filter tabs")
	testing.expect_value(t, f.app.overview.props.hints[0], gui_widgets.Overview_Hint{"Open", "↵"})
	tab_row := f.app.overview.props.theme.row_h

	card, _ := _card(t, &f, "never shown")
	testing.expect_value(t, card.subtitle, "term · claude")
	testing.expect_value(t, card.image_count, 0)
	testing.expect_value(t, card.meta, "")
	card, _ = _card(t, &f, "New Tab")
	testing.expect(t, card.is_action_card && !card.closable)
	testing.expect_value(t, card.caption, "⌘T")
	testing.expect(t, overview_theme(.Popups).row_h < tab_row, "popups have smaller cards")

	// The arrow keys and Enter open a tab.
	_press(t, &f, sdl3.K_RIGHT, .RIGHT)
	_enter(t, &f)
	testing.expect(t, !overview_is_open(&f.app.overview), "opening a tab closes the Overview")
	testing.expect_value(t, _active_tab_id(&f), second)
}

@(test)
test_overview_drills_into_a_group_and_back :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web, api := _add_group(&f, "WEB"), _add_group(&f, "API")
	one, _ := _add_tab(&f, "one", web)
	_, _ = _add_tab(&f, "two", api)
	_select(&f, one)

	_open(t, &f, app_overview_home(f.app))
	_, target := _card(t, &f, "API")
	_do(t, &f, {kind = .Activate, target = target})
	o := &f.app.overview
	_expect_titles(t, &f, "two", "New Tab")
	testing.expect_value(t, o.props.esc.label, "Back to Groups")
	testing.expect_value(t, o.props.filter_placeholder, "Filter tabs in API")
	testing.expect_value(t, len(o.props.breadcrumbs), 1)
	testing.expect_value(t, o.props.breadcrumbs[0].label, "API")
	testing.expect(t, o.props.breadcrumbs[0].badge_color != 0, "a group's crumb is its badge")
	card, _ := _card(t, &f, "two")
	testing.expect_value(t, card.badge, "")

	// Every tab, whatever its group, names its group.
	_do(t, &f, {kind = .Escape})
	testing.expect_value(t, overview_place(o).level, Overview_Level.Groups)
	app_overview_toggle(f.app, {level = .Tabs})
	_run(t, &f)
	card, _ = _card(t, &f, "two")
	testing.expect_value(t, card.badge, "API")

	// A group that goes away takes its open list along.
	overview_close(o)
	_open(t, &f, app_overview_home(f.app))
	_do(t, &f, {kind = .Activate, target = {kind = .Group, group_id = api}})
	testing.expect_value(t, o.depth, 2)
	_ = tabs_feat.tabs_manager_remove_group(&f.app.tabs_mgr, api)
	_run(t, &f)
	testing.expect_value(t, o.depth, 1)
	_expect_titles(t, &f, "WEB", "two", "New Group")
}

@(test)
test_overview_popups_level :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	here, _ := _add_tab(&f, "here")
	tab, sess := _add_tab(&f, "with popups")
	_select(&f, here)
	picker := core_terminal.Terminal_Surface{id = 7, kind = .Popup, visible = true, accept_input = true}
	picker.title_len = copy(picker.title_buf[:], "picker")
	append(&sess.term.surfaces, picker)
	append(&sess.term.surfaces, core_terminal.Terminal_Surface{id = 8, kind = .Popup, visible = true})
	append(&sess.term.surfaces, core_terminal.Terminal_Surface{id = 9, kind = .Popup, visible = false})

	_open(t, &f, {level = .Tabs})
	card, _ := _card(t, &f, "with popups")
	testing.expect_value(t, card.sub_label, "2 popups")
	_click(t, &f, "2 popups")
	o := &f.app.overview
	testing.expect_value(t, overview_place(o).level, Overview_Level.Popups)
	_expect_titles(t, &f, "picker", "Popup")
	testing.expect_value(t, o.props.esc.label, "Back to All Tabs")
	testing.expect_value(t, o.props.filter_placeholder, "Filter popups in with popups")
	testing.expect_value(t, len(o.props.breadcrumbs), 2)
	testing.expect_value(t, o.props.breadcrumbs[1], gui_widgets.Overview_Crumb{label = "with popups"})

	// The first breadcrumb goes back; the way in is remembered as the selection.
	_click(t, &f, "All Tabs")
	testing.expect_value(t, overview_place(o).level, Overview_Level.Tabs)

	_do(t, &f, {kind = .Show_Popups, target = {kind = .Tab, tab_id = tab}})
	_, target := _card(t, &f, "picker")
	_do(t, &f, {kind = .Activate, target = target})
	testing.expect(t, !overview_is_open(o), "a popup opens with its tab")
	testing.expect_value(t, _active_tab_id(&f), tab)
	focused := mux_feat.multiplexer_get_focused_pane(&f.app.mux)
	testing.expect(t, focused != nil && focused.surface_id == 7, "the popup has focus")

	// Popups that all close leave their list.
	_open(t, &f, {level = .Tabs})
	_do(t, &f, {kind = .Show_Popups, target = {kind = .Tab, tab_id = tab}})
	for &surface in sess.term.surfaces do surface.visible = false
	_run(t, &f)
	testing.expect_value(t, overview_place(o).level, Overview_Level.Tabs)
}

@(test)
test_overview_background_level :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, _ = _add_tab(&f, "tab")
	reg := &f.app.session_reg
	o := &f.app.overview

	// Opened by its shortcut it says that there are none, and how to get one.
	app_execute_action(f.app, .Sessions_Toggle)
	_run(t, &f)
	testing.expect_value(t, overview_place(o).level, Overview_Level.Background)
	testing.expect_value(t, len(o.cards), 0)
	testing.expect(t, strings.contains(o.props.empty_title, "⌥⌘B"), o.props.empty_title)

	_ = sess_feat.session_registry_apply_row(reg, {id = 3, state = .Exit, title = "gone"}, "", false)
	_ = sess_feat.session_registry_apply_row(reg, {id = 5, state = .Prompt, title = "here", cwd = "/src/web", elapsed_s = 120}, "", false)
	_ = sess_feat.session_registry_apply_row(reg, {id = 5, state = .Prompt, title = "there"}, "box", false)
	_ = sess_feat.session_registry_apply_row(reg, {id = 9, state = .Running, process = "make"}, "", false)
	_run(t, &f)
	_expect_titles(t, &f, "make", "here", "there", "gone")
	testing.expect_value(t, o.props.esc.label, "Close Background Sessions")
	testing.expect_value(t, o.props.hints[0], gui_widgets.Overview_Hint{"Peek", "↵"})

	card, target := _card(t, &f, "here")
	testing.expect_value(t, card.caption, "web · age 2m")
	testing.expect_value(t, card.image_count, 0)
	testing.expect(t, card.closable)
	other, there := _card(t, &f, "there")
	testing.expect(t, card.id != other.id, "the same id on a peer is another card")
	testing.expect_value(t, other.caption, "peer box · age 0s")
	testing.expect(t, !other.closable, "a peer's session is not killed from here")

	// Even if asked to: nothing happens. This machine's asks first.
	_do(t, &f, {kind = .Close, target = there})
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Idle)
	_do(t, &f, {kind = .Close, target = target})
	testing.expect_value(t, f.app.quit.kind, End_Kind.Kill_Session)
	testing.expect_value(t, f.app.quit.session_id, u32(5))
	quit_dialog_handle_key(f.app, sdl3.K_ESCAPE)

	// One that ended, or whose core cannot be reached, leaves the list open.
	_, gone := _card(t, &f, "gone")
	_do(t, &f, {kind = .Activate, target = gone})
	_do(t, &f, {kind = .Activate, target = target})
	testing.expect(t, overview_is_open(o) && !f.app.peek.active, "still open")
	testing.expect_value(t, len(f.app.tabs_mgr.entries), 1)

	// The peer's name finds its sessions.
	_type(t, &f, "box")
	_expect_titles(t, &f, "there")
}

// Failed comes before needs you, before unread; the tab on screen never waits.
@(test)
test_overview_waiting_level :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	active, on_screen := _add_tab(&f, "active")
	_, unread := _add_tab(&f, "unread")
	_, blocked := _add_tab(&f, "blocked")
	_, failed := _add_tab(&f, "failed")
	_, _ = _add_tab(&f, "quiet")
	_select(&f, active)
	unread.notify_unread = 2
	blocked.program_status.state = .Blocked
	failed.program_status.state = .Error
	on_screen.program_status.state = .Error

	testing.expect_value(t, overview_waiting(f.app, 0), Overview_Status.None)
	testing.expect_value(t, overview_waiting(f.app, 1), Overview_Status.Unread)
	testing.expect_value(t, overview_waiting(f.app, 2), Overview_Status.Needs_You)
	testing.expect_value(t, overview_waiting(f.app, 3), Overview_Status.Failed)
	testing.expect_value(t, overview_waiting(f.app, 4), Overview_Status.None)
	testing.expect_value(t, overview_waiting(f.app, -1), Overview_Status.None)
	testing.expect_value(t, overview_waiting(f.app, 5), Overview_Status.None)

	_open(t, &f, {level = .Waiting})
	_expect_titles(t, &f, "failed", "blocked", "unread")
	card, _ := _card(t, &f, "blocked")
	testing.expect_value(t, card.status_text, "needs you")
	testing.expect_value(t, f.app.overview.props.esc.label, "Close Waiting List")

	// Opening one ends its waiting.
	_, target := _card(t, &f, "unread")
	_do(t, &f, {kind = .Activate, target = target})
	testing.expect_value(t, unread.notify_unread, u32(0))
}

// ----------------------------------------------------------------------------
// Filter, Esc, shortcuts
// ----------------------------------------------------------------------------

@(test)
test_overview_filter_and_escape_in_layers :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web, api := _add_group(&f, "WEB"), _add_group(&f, "API")
	one, _ := _add_tab(&f, "server", web)
	_, _ = _add_tab(&f, "logs", web)
	_, _ = _add_tab(&f, "worker", api)
	_select(&f, one)
	o := &f.app.overview

	_open(t, &f, app_overview_home(f.app))
	_do(t, &f, {kind = .Activate, target = {kind = .Group, group_id = web}})
	_type(t, &f, "LOG")
	_expect_titles(t, &f, "logs") // no New Tab card among matches
	testing.expect_value(t, o.props.esc.label, "Clear Filter")

	// Esc empties the filter, then goes up, then closes.
	_escape(t, &f)
	testing.expect_value(t, len(o.filter), 0)
	testing.expect_value(t, o.depth, 2)
	_expect_titles(t, &f, "server", "logs", "New Tab")
	_escape(t, &f)
	testing.expect_value(t, o.depth, 1)
	testing.expect(t, o.targets[o.selected].group_id == web, "the group that was open is selected")
	_escape(t, &f)
	testing.expect(t, !overview_is_open(o), "closed")
}

@(test)
test_overview_empty_filter_offers_all_groups :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web, api := _add_group(&f, "WEB"), _add_group(&f, "API")
	_, _ = _add_tab(&f, "server", web)
	worker, _ := _add_tab(&f, "worker", api)
	o := &f.app.overview

	_open(t, &f, app_overview_home(f.app))
	_do(t, &f, {kind = .Activate, target = {kind = .Group, group_id = web}})
	_type(t, &f, "work")
	testing.expect_value(t, len(o.cards), 0)
	testing.expect_value(t, o.props.empty_title, "No tabs in WEB match “work”.")
	testing.expect_value(t, o.props.empty_primary, gui_widgets.Overview_Hint{"Search All Groups", "↵"})
	testing.expect_value(t, len(o.props.hints), 0)

	_click(t, &f, "Clear Filter")
	testing.expect_value(t, len(o.filter), 0)
	_expect_titles(t, &f, "server", "New Tab")

	// Enter searches everywhere with the same filter; the match opens.
	_type(t, &f, "work")
	_enter(t, &f)
	testing.expect_value(t, string(o.filter[:]), "work")
	testing.expect_value(t, o.depth, 3)
	_expect_titles(t, &f, "worker")
	_enter(t, &f)
	testing.expect_value(t, _active_tab_id(&f), worker)

	// Among all tabs there is nowhere wider to look.
	_open(t, &f, {level = .Tabs})
	_type(t, &f, "zzz")
	testing.expect_value(t, o.props.empty_primary, gui_widgets.Overview_Hint{})
	testing.expect_value(t, o.props.empty_title, "No tabs match “zzz”.")
}

@(test)
test_overview_shortcuts :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, _ = _add_tab(&f, "one")
	_, _ = _add_tab(&f, "two")
	o := &f.app.overview
	GUI_SHIFT :: sdl3.KMOD_GUI | sdl3.KMOD_SHIFT

	_open(t, &f, {level = .Tabs})
	// Another list takes this one's place, a tab shortcut does nothing.
	_press(t, &f, sdl3.K_A, .A, sdl3.KMOD_GUI | sdl3.KMOD_ALT)
	testing.expect_value(t, overview_place(o).level, Overview_Level.Background)
	_press(t, &f, sdl3.K_2, ._2, sdl3.KMOD_GUI)
	testing.expect_value(t, f.app.tabs_mgr.active_idx, 0)
	testing.expect(t, overview_is_open(o), "still open")
	// The key of the Actions hint clears the scrollback in a terminal: never the hidden one's.
	testing.expect(t, .Scroll_Clear not_in OVERVIEW_SHORTCUTS)
	_press(t, &f, sdl3.K_K, .K, sdl3.KMOD_GUI)
	testing.expect(t, overview_is_open(o), "still open after the key of the hint")
	_press(t, &f, sdl3.K_A, .A, GUI_SHIFT)
	testing.expect_value(t, overview_place(o).level, Overview_Level.Tabs)
	_press(t, &f, sdl3.K_A, .A, GUI_SHIFT)
	testing.expect(t, !overview_is_open(o), "the same list closes")

	// The palette and the Overview are never open together.
	_open(t, &f, {level = .Tabs})
	_press(t, &f, sdl3.K_P, .P, GUI_SHIFT)
	testing.expect(t, f.app.cmd_center.visible && !overview_is_open(o), "the palette took over")
	_open(t, &f, {level = .Tabs})
	testing.expect(t, !f.app.cmd_center.visible && overview_is_open(o), "and back")
}

@(test)
test_overview_new_tab_card :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web := _add_group(&f, "WEB")
	_, _ = _add_tab(&f, "one", web)
	o := &f.app.overview
	_open(t, &f, app_overview_home(f.app))
	_do(t, &f, {kind = .Activate, target = {kind = .Group, group_id = web}})

	// No session came: the cards stay.
	_, target := _card(t, &f, "New Tab")
	_do(t, &f, {kind = .Activate, target = target})
	testing.expect_value(t, len(f.app.tabs_mgr.entries), 1)
	testing.expect_value(t, o.depth, 2)

	f.spawns = true
	_press(t, &f, sdl3.K_T, .T, sdl3.KMOD_GUI)
	testing.expect(t, !overview_is_open(o), "the new tab is shown")
	testing.expect_value(t, len(f.app.tabs_mgr.entries), 2)
	_, active := tabs_feat.tabs_manager_get_active(&f.app.tabs_mgr)
	testing.expect_value(t, active.group_id, web)
}

// ----------------------------------------------------------------------------
// Closing
// ----------------------------------------------------------------------------

@(test)
test_overview_close_asks_and_steps_aside :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web := _add_group(&f, "WEB")
	_, _ = _add_tab(&f, "one", web)
	_, _ = _add_tab(&f, "two", web)
	loose, _ := _add_tab(&f, "loose")
	_ = tabs_feat.tabs_manager_set_custom_title(&f.app.tabs_mgr, 2, "loose") // layout retitles the shown tab
	_select(&f, loose)
	// Without a core to ask, every linked pane counts as running a program, so the dialog comes.
	for sess, i in f.sessions do f.app.clients.local.links[i] = {state = .Attached, id = u32(10 + i), sess = sess}
	o := &f.app.overview
	_open(t, &f, app_overview_home(f.app))

	_, target := _card(t, &f, "WEB")
	_do(t, &f, {kind = .Close, target = target})
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Asking)
	testing.expect_value(t, f.app.quit.group_id, web)
	testing.expect(t, overview_is_open(o) && overview_is_shown(o), "overview stays visible behind the gui dialog scrim")
	testing.expect(t, gui_host_takes_keys(&f.app.gui), "the gui dialog has the keys")

	quit_dialog_handle_key(f.app, sdl3.K_ESCAPE)
	_run(t, &f)
	testing.expect(t, overview_is_shown(o), "the cards are back")
	_expect_titles(t, &f, "WEB", "loose", "New Group")

	_do(t, &f, {kind = .Close, target = target})
	quit_dialog_handle_key(f.app, sdl3.K_RETURN)
	_run(t, &f)
	_expect_titles(t, &f, "loose", "New Group")
	testing.expect(t, tabs_feat.tabs_manager_find_group(&f.app.tabs_mgr, web) == nil, "the group is gone")

	// A card may stand for something that is gone by now.
	_do(t, &f, {kind = .Close, target = target})
	_do(t, &f, {kind = .Close, target = {kind = .Tab, tab_id = 999}})
	_do(t, &f, {kind = .Activate, target = {kind = .Tab, tab_id = 999}})
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Idle)
	testing.expect(t, overview_is_open(o), "still open")
}

// ----------------------------------------------------------------------------
// Pictures
// ----------------------------------------------------------------------------

// _draw_terminal is what the raster of the terminal layer does around the drawing.
@(private = "file")
_draw_terminal :: proc(f: ^Fixture) -> (captured: bool) {
	composer_view_snapshot_tabs(&f.app.composer, ENCODER, &f.terminal, &f.app.tabs_mgr, AREA)
	captured = composer_view_capture_drawn(&f.app.composer, ENCODER, &f.terminal)
	if captured do gui.invalidate(&f.app.gui.ui)
	return captured
}

@(test)
test_overview_pictures :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app, h := f.app, &f.app.gui
	first, _ := _add_tab(&f, "first")
	_, _ = _add_tab(&f, "never shown")
	_select(&f, first)
	testing.expect(t, !_draw_terminal(&f), "nothing asks for a picture yet")

	// Opening takes the active tab's picture from the coming frame.
	_open(t, &f, {level = .Tabs})
	card, _ := _card(t, &f, "first")
	testing.expect_value(t, card.image_count, 0)
	testing.expect(t, _draw_terminal(&f), "captured")
	testing.expect(t, !_draw_terminal(&f), "once")
	_run(t, &f)
	card, _ = _card(t, &f, "first")
	if !testing.expect_value(t, card.image_count, 1) do return
	testing.expect(t, abs(card.image_aspects[0] - AREA.w / AREA.h) < 0.01, "the picture keeps the shape of the tab")
	never, _ := _card(t, &f, "never shown")
	testing.expect_value(t, never.image_count, 0)

	// The renderer gets the store's own view.
	picture := snapshot.snapshot_get(&app.composer.snapshots, snapshot.Snapshot_Key(first))
	testing.expect(t, gui_host_resolve_image(h, card.images[0]) == picture.view, "the picture's view")
	testing.expect(t, gui_host_encode(h, ENCODER, VIEW, WINDOW, {}, .Load), "drawn")
	testing.expect_value(t, h.images_gone, 0)
	testing.expect_value(t, h.draw_error, prim.Push_Error.None)
	testing.expect(t, gui_host_resolve_image(h, {key = 999, version = 1}) == nil, "unknown")

	// A picture taken again after the frame was built is not passed off as the old one: the
	// next frame names the new one, and no error is reported.
	app.composer.capture_drawn = true
	testing.expect(t, composer_view_capture_drawn(&app.composer, ENCODER, &f.terminal), "captured again")
	testing.expect(t, gui_host_resolve_image(h, card.images[0]) == nil, "the old version is gone")
	_ = gui_host_encode(h, ENCODER, VIEW, WINDOW, {}, .Load)
	testing.expect_value(t, h.images_gone, 1)
	testing.expect_value(t, h.draw_error, prim.Push_Error.None)
	_run(t, &f)
	_ = gui_host_encode(h, ENCODER, VIEW, WINDOW, {}, .Load)
	testing.expect_value(t, h.images_gone, 0)
}

// ----------------------------------------------------------------------------
// Cost
// ----------------------------------------------------------------------------

@(test)
test_overview_rests_and_does_not_allocate :: proc(t: ^testing.T) {
	heap, temp: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	mem.tracking_allocator_init(&temp, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&heap)
	defer mem.tracking_allocator_destroy(&temp)

	f: Fixture
	_setup(t, &f, mem.tracking_allocator(&heap))
	defer _teardown(&f)
	web := _add_group(&f, "WEB")
	for title in ([?]string{"a", "b", "c", "d"}) do _, _ = _add_tab(&f, title, web)
	_open(t, &f, {level = .Tabs})

	// At rest a sync asks for no frame.
	app_overview_sync(f.app)
	testing.expect(t, !overview_has_work(&f.app.overview))
	testing.expect(t, app_gui_wait_ms(f.app) != 0, "nothing to do")
	_ = tabs_feat.tabs_manager_set_custom_title(&f.app.tabs_mgr, 1, "renamed")
	app_overview_sync(f.app)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))

	context.allocator = mem.tracking_allocator(&heap)
	context.temp_allocator = mem.tracking_allocator(&temp)
	step :: proc(f: ^Fixture) {
		gui.invalidate(&f.app.gui.ui)
		app_gui_frame(f.app)
		_ = gui_host_encode(&f.app.gui, ENCODER, VIEW, WINDOW, {}, .Load)
	}
	for _ in 0 ..< 8 do step(&f) // fills the arena and the glyph caches
	heap_before, temp_before := heap.total_allocation_count, temp.total_allocation_count
	for _ in 0 ..< 64 do step(&f)
	testing.expect_value(t, heap.total_allocation_count, heap_before)
	testing.expect_value(t, temp.total_allocation_count, temp_before)

	// Nor does it while cards are selected and their menu is open.
	o := &f.app.overview
	o.multi_select = true
	append(&o.selected_ids, o.cards[0].id, o.cards[1].id)
	overview_menu_open(o, {}, {100, 100, 1, 1})
	for _ in 0 ..< 8 do step(&f)
	heap_before, temp_before = heap.total_allocation_count, temp.total_allocation_count
	for _ in 0 ..< 64 do step(&f)
	testing.expect_value(t, heap.total_allocation_count, heap_before)
	testing.expect_value(t, temp.total_allocation_count, temp_before)
	testing.expect(t, o.menu.open && o.multi_select, "still selecting")
	_expect_titles(t, &f, "a", "renamed", "c", "d", "New Tab")
}

@(test)
test_overview_o3_menu_move_and_color :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web := _add_group(&f, "WEB")
	api := _add_group(&f, "API")
	tab_id, _ := _add_tab(&f, "server", web)
	_, _ = _add_tab(&f, "client", api)
	o := &f.app.overview

	// Open Tabs list and open Actions menu for 'server' via shortcut.
	_open(t, &f, {level = .Tabs})
	testing.expect(t, app_overview_shortcut(f.app, .Overview_Actions))
	_run(t, &f)
	testing.expect(t, o.menu.open, "Actions menu opens")
	testing.expect(t, o.menu.item_count >= 5, "Tab menu has items")

	// Trigger Move to Group submenu -> move 'server' into API.
	o.menu.submenu_open = true
	app_overview_sync(f.app)
	testing.expect(t, o.menu.submenu_count >= 2, "submenu lists other group + Remove from Group")
	o.menu.pending_cmd = OVERVIEW_MOVE_GROUP_BASE + u64(api)
	_run(t, &f)
	testing.expect(t, !o.menu.open, "menu closes after action")
	idx := tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, tab_id)
	testing.expect_value(t, f.app.tabs_mgr.entries[idx].group_id, api)

	// Open Groups list and change API group color via swatch action, then Ungroup.
	_open(t, &f, {level = .Groups})
	overview_menu_open(o, {kind = .Group, group_id = api}, {})
	app_overview_sync(f.app)
	testing.expect(t, o.menu.open)
	o.menu.pending_cmd = u64(Overview_Menu_Cmd.Color)
	o.menu.pending_swatch = 2
	_run(t, &f)
	g := tabs_feat.tabs_manager_find_group(&f.app.tabs_mgr, api)
	testing.expect(t, g != nil)
	testing.expect_value(t, g.color, tabs_feat.group_color_at(2))

	overview_menu_open(o, {kind = .Group, group_id = api}, {})
	o.menu.pending_cmd = u64(Overview_Menu_Cmd.Ungroup)
	_run(t, &f)
	testing.expect(t, tabs_feat.tabs_manager_find_group(&f.app.tabs_mgr, api) == nil, "group removed by Ungroup")
	idx2 := tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, tab_id)
	testing.expect_value(t, f.app.tabs_mgr.entries[idx2].group_id, u32(0))
}

@(test)
test_overview_o3_inline_rename :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web := _add_group(&f, "WEB")
	tab_id, _ := _add_tab(&f, "old-tab", web)
	o := &f.app.overview

	_open(t, &f, {level = .Tabs})
	overview_rename_begin(f.app, {kind = .Tab, tab_id = tab_id})
	app_overview_sync(f.app)
	testing.expect_value(t, o.props.esc.label, "Cancel")
	testing.expect_value(t, len(o.props.hints), 1)
	testing.expect_value(t, o.props.hints[0].label, "Save")

	// Edit buffer and commit.
	clear(&o.rename_buf)
	append(&o.rename_buf, ..transmute([]u8)string("new-tab"))
	overview_rename_commit(f.app)
	idx := tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, tab_id)
	testing.expect_value(t, tabs_feat.tab_entry_title(&f.app.tabs_mgr.entries[idx]), "new-tab")
	testing.expect_value(t, o.rename_target.kind, Overview_Target_Kind.None)

	// Group rename cancel keeps old name.
	_open(t, &f, {level = .Groups})
	overview_rename_begin(f.app, {kind = .Group, group_id = web})
	clear(&o.rename_buf)
	append(&o.rename_buf, ..transmute([]u8)string("IGNORED"))
	overview_rename_cancel(o)
	g := tabs_feat.tabs_manager_find_group(&f.app.tabs_mgr, web)
	testing.expect_value(t, tabs_feat.group_name(g), "WEB")
}

@(test)
test_overview_o3_drag_reorder_and_drop_on_group :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	t1, _ := _add_tab(&f, "first")
	t2, _ := _add_tab(&f, "second")
	t3, _ := _add_tab(&f, "third")
	o := &f.app.overview

	_open(t, &f, {level = .Tabs})
	// Reorder: drag 'third' (t3) to gap 0 (before first card).
	overview_apply_drop(f.app, {kind = .Tab, tab_id = t3}, 0, {})
	app_overview_sync(f.app)
	testing.expect(t, f.app.tabs_mgr.arranged, "manual order recorded")
	testing.expect_value(t, o.targets[0].tab_id, t3)
	_ = t1
	_ = t2

	// Drop ungrouped tab onto a group card in Groups level.
	grp := _add_group(&f, "OPS")
	_open(t, &f, {level = .Groups})
	overview_apply_drop(f.app, {kind = .Tab, tab_id = t3}, 0, {kind = .Group, group_id = grp})
	idx := tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, t3)
	testing.expect_value(t, f.app.tabs_mgr.entries[idx].group_id, grp)
}

@(test)
test_overview_o3_layered_esc :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web := _add_group(&f, "WEB")
	tab_id, _ := _add_tab(&f, "api", web)
	o := &f.app.overview

	_open(t, &f, {level = .Tabs})
	append(&o.filter, ..transmute([]u8)string("api"))
	overview_rename_begin(f.app, {kind = .Tab, tab_id = tab_id})
	overview_menu_open(o, {kind = .Tab, tab_id = tab_id}, {})
	o.menu.submenu_open = true

	// Esc 1: closes submenu, keeps menu open.
	o.pending = {kind = .Escape}
	_ = app_overview_run(f.app)
	testing.expect(t, !o.menu.submenu_open && o.menu.open, "Esc 1 closes submenu")

	// Esc 2: closes menu.
	o.pending = {kind = .Escape}
	_ = app_overview_run(f.app)
	testing.expect(t, !o.menu.open && overview_is_open(o), "Esc 2 closes menu")

	// Start rename again, then Esc 3 cancels rename (keeping filter).
	overview_rename_begin(f.app, {kind = .Tab, tab_id = tab_id})
	o.pending = {kind = .Escape}
	_ = app_overview_run(f.app)
	testing.expect(t, o.rename_target.kind == .None && len(o.filter) > 0, "Esc 3 cancels rename")

	// Esc 4: clears filter.
	o.pending = {kind = .Escape}
	_ = app_overview_run(f.app)
	testing.expect(t, len(o.filter) == 0 && overview_is_open(o), "Esc 4 clears filter")

	// Esc 5: closes Overview.
	o.pending = {kind = .Escape}
	_ = app_overview_run(f.app)
	testing.expect(t, !overview_is_open(o), "Esc 5 closes Overview")
}

// ----------------------------------------------------------------------------
// Multi-select
// ----------------------------------------------------------------------------

@(private = "file")
_text_center :: proc(t: ^testing.T, f: ^Fixture, text: string, loc := #caller_location) -> (x, y: f32) {
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Text && c.text == text do return c.rect.x + c.rect.w / 2, c.rect.y + c.rect.h / 2
	testing.expectf(t, false, "%q is not on screen", text, loc = loc)
	return
}

// _hold presses the card named title for a second, by the app's clock, and lets go.
@(private = "file")
_hold :: proc(t: ^testing.T, f: ^Fixture, title: string, loc := #caller_location) {
	x, y := _text_center(t, f, title, loc)
	_ = _send(&f.app.gui, _motion(x, y))
	_run(t, f, loc)
	_ = _send(&f.app.gui, _button(true, x, y))
	_run(t, f, loc)
	f.app.start_time = time.time_add(f.app.start_time, -time.Second)
	_run(t, f, loc)
	_ = _send(&f.app.gui, _button(false, x, y))
	_run(t, f, loc)
}

@(private = "file")
_right_click :: proc(t: ^testing.T, f: ^Fixture, title: string, loc := #caller_location) {
	x, y := _text_center(t, f, title, loc)
	_ = _send(&f.app.gui, _motion(x, y))
	_run(t, f, loc)
	_ = _send(&f.app.gui, _button(true, x, y, sdl3.BUTTON_RIGHT))
	_run(t, f, loc)
	_ = _send(&f.app.gui, _button(false, x, y, sdl3.BUTTON_RIGHT))
	_run(t, f, loc)
}

// _choose starts multi-select with the cards of these titles.
@(private = "file")
_choose :: proc(t: ^testing.T, f: ^Fixture, titles: ..string, loc := #caller_location) {
	_hold(t, f, titles[0], loc)
	for title in titles[1:] do _click(t, f, title, loc)
	testing.expect(t, f.app.overview.multi_select, "selecting", loc = loc)
	testing.expect_value(t, len(f.app.overview.selected_ids), len(titles), loc)
}

@(private = "file")
_expect_checked :: proc(t: ^testing.T, f: ^Fixture, want: ..string, loc := #caller_location) {
	count := 0
	for card in f.app.overview.cards do if card.checked do count += 1
	testing.expect_value(t, count, len(want), loc)
	for title in want {
		card, _ := _card(t, f, title, loc)
		testing.expectf(t, card.checked, "%q is checked", title, loc = loc)
	}
}

@(private = "file")
_expect_menu :: proc(t: ^testing.T, f: ^Fixture, want: ..string, loc := #caller_location) {
	m := &f.app.overview.menu
	testing.expect(t, m.open && m.batch, "the batch menu is open", loc = loc)
	labels := make([dynamic]string, context.temp_allocator)
	for item in m.items[:m.item_count] do if item.kind != .Separator do append(&labels, item.label)
	if !testing.expect_value(t, len(labels), len(want), loc) do return
	for label, i in labels do testing.expect_value(t, label, want[i], loc)
}

@(private = "file")
_group_of :: proc(f: ^Fixture, tab_id: u32) -> u32 {
	idx := tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, tab_id)
	return f.app.tabs_mgr.entries[idx].group_id if idx >= 0 else 0
}

// _link_all makes every pane count as running a program: without a core to ask, closing one
// brings the dialog.
@(private = "file")
_link_all :: proc(f: ^Fixture) {
	for sess, i in f.sessions do f.app.clients.local.links[i] = {state = .Attached, id = u32(10 + i), sess = sess}
}

@(test)
test_overview_long_press_selects_and_clicks_toggle :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	for title in ([?]string{"one", "two", "three"}) do _, _ = _add_tab(&f, title)
	for title, i in ([?]string{"one", "two", "three"}) do _ = tabs_feat.tabs_manager_set_custom_title(&f.app.tabs_mgr, i, title) // closing retitles the shown tab
	o := &f.app.overview
	_open(t, &f, {level = .Tabs})
	card, _ := _card(t, &f, "one")
	testing.expect(t, card.selectable && !card.checked)
	card, _ = _card(t, &f, "New Tab")
	testing.expect(t, !card.selectable, "an action card is nothing to select")

	_hold(t, &f, "one")
	testing.expect(t, o.multi_select && overview_is_open(o), "holding selects, letting go opens nothing")
	_expect_checked(t, &f, "one")
	testing.expect(t, o.props.multi_select)
	testing.expect_value(t, o.props.esc, gui_widgets.Overview_Hint{"Done", "esc"})
	if !testing.expect_value(t, len(o.props.hints), 2) do return
	testing.expect_value(t, o.props.hints[0], gui_widgets.Overview_Hint{label = "1 selected"})
	testing.expect_value(t, o.props.hints[1].label, "Actions")
	testing.expect_value(t, o.props.hints[1].key, "⌘K")

	_click(t, &f, "two")
	_expect_checked(t, &f, "one", "two")
	_click(t, &f, "2 selected") // only says how many
	_expect_checked(t, &f, "one", "two")
	_click(t, &f, "one")
	_expect_checked(t, &f, "two")

	// A card that goes takes its selection along.
	_click(t, &f, "three")
	app_close_tab(f.app, 2)
	_run(t, &f)
	testing.expect_value(t, len(o.selected_ids), 1)
	testing.expect_value(t, o.props.hints[0].label, "1 selected")

	// With nothing selected there is no menu, until a right click selects a card.
	_click(t, &f, "two")
	testing.expect(t, o.multi_select && len(o.selected_ids) == 0, "still selecting")
	testing.expect(t, app_overview_shortcut(f.app, .Overview_Actions))
	_click(t, &f, "Actions")
	testing.expect(t, !o.menu.open, "nothing to act on")
	_right_click(t, &f, "two")
	_expect_checked(t, &f, "two")
	_expect_menu(t, &f, "Move to Group", "Keep in Background", "Close Tab")
}

@(test)
test_overview_multi_select_ends :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web := _add_group(&f, "WEB")
	_, _ = _add_tab(&f, "one", web)
	_, _ = _add_tab(&f, "two", web)
	o := &f.app.overview
	_open(t, &f, {level = .Groups})
	_do(t, &f, {kind = .Activate, target = {kind = .Group, group_id = web}})
	_type(t, &f, "o") // both match

	// Esc: submenu, menu, multi-select, filter, level.
	_choose(t, &f, "one", "two")
	testing.expect(t, app_overview_shortcut(f.app, .Overview_Actions))
	_run(t, &f)
	_click(t, &f, "Move to Group")
	testing.expect(t, o.menu.submenu_open)
	_escape(t, &f)
	testing.expect(t, o.menu.open && !o.menu.submenu_open && o.multi_select, "Esc 1 closes the submenu")
	_escape(t, &f)
	testing.expect(t, !o.menu.open && o.multi_select, "Esc 2 closes the menu")
	_expect_checked(t, &f, "one", "two")
	_escape(t, &f)
	testing.expect(t, !o.multi_select && len(o.selected_ids) == 0, "Esc 3 ends multi-select")
	testing.expect(t, o.depth == 2 && len(o.filter) == 1, "and only that")
	_expect_checked(t, &f)
	_escape(t, &f)
	testing.expect(t, o.depth == 2 && len(o.filter) == 0, "Esc 4 clears the filter")

	// Any way out of the place ends it too.
	_choose(t, &f, "one")
	_do(t, &f, {kind = .Breadcrumb, crumb = 0})
	testing.expect(t, o.depth == 1 && !o.multi_select && len(o.selected_ids) == 0, "up")
	_choose(t, &f, "WEB")
	_do(t, &f, {kind = .Activate, target = {kind = .Group, group_id = web}})
	testing.expect(t, o.depth == 2 && !o.multi_select && len(o.selected_ids) == 0, "down")
	_choose(t, &f, "one")
	overview_close(o)
	testing.expect(t, !o.multi_select && len(o.selected_ids) == 0, "closed")
}

@(test)
test_overview_batch_move_to_group :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web, api := _add_group(&f, "web"), _add_group(&f, "api")
	one, _ := _add_tab(&f, "one", web)
	two, _ := _add_tab(&f, "two")
	three, _ := _add_tab(&f, "three")
	o := &f.app.overview

	_open(t, &f, {level = .Tabs})
	_choose(t, &f, "one", "two")
	_click(t, &f, "Actions")
	_expect_menu(t, &f, "Move to Group", "Keep in Background", "Close 2 Tabs")
	_click(t, &f, "Move to Group")
	m := &o.menu
	if !testing.expect_value(t, m.submenu_count, 4) do return
	for want, i in ([?]string{"web", "api", "", "New Group…"}) do testing.expect_value(t, m.submenu_items[i].label, want)
	_click(t, &f, "api")
	testing.expect_value(t, _group_of(&f, one), api)
	testing.expect_value(t, _group_of(&f, two), api)
	testing.expect_value(t, _group_of(&f, three), 0)
	testing.expect(t, !o.multi_select && !o.menu.open && overview_is_open(o), "an action ends multi-select")

	// One new group takes them all.
	_choose(t, &f, "two", "three")
	_click(t, &f, "Actions")
	_click(t, &f, "Move to Group")
	_click(t, &f, "New Group…")
	testing.expect_value(t, len(f.app.tabs_mgr.groups), 3)
	fresh := _group_of(&f, two)
	testing.expect(t, fresh != 0 && fresh != web && fresh != api, "a group of their own")
	testing.expect_value(t, _group_of(&f, three), fresh)
	testing.expect_value(t, _group_of(&f, one), api)
	testing.expect(t, !o.multi_select)
}

@(test)
test_overview_batch_group_color_and_ungroup :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web, api, ops := _add_group(&f, "web"), _add_group(&f, "api"), _add_group(&f, "ops")
	one, _ := _add_tab(&f, "one", web)
	two, _ := _add_tab(&f, "two", api)
	three, _ := _add_tab(&f, "three", ops)
	tm := &f.app.tabs_mgr
	o := &f.app.overview
	ops_color := tabs_feat.tabs_manager_find_group(tm, ops).color
	_ = tabs_feat.tabs_manager_set_group_color(tm, web, 0)
	_ = tabs_feat.tabs_manager_set_group_color(tm, api, 1)

	_open(t, &f, {level = .Groups})
	_choose(t, &f, "WEB", "API")
	_click(t, &f, "Actions")
	_expect_menu(t, &f, "Color", "Ungroup 2 Groups", "Close 2 Groups")
	testing.expect_value(t, o.menu.items[0].swatch, 0) // two colours: none is the one in use
	o.menu.pending_cmd, o.menu.pending_swatch = u64(Overview_Menu_Cmd.Color), 3
	_run(t, &f)
	testing.expect_value(t, tabs_feat.tabs_manager_find_group(tm, web).color, tabs_feat.group_color_at(3))
	testing.expect_value(t, tabs_feat.tabs_manager_find_group(tm, api).color, tabs_feat.group_color_at(3))
	testing.expect_value(t, tabs_feat.tabs_manager_find_group(tm, ops).color, ops_color)
	testing.expect(t, !o.multi_select)

	_choose(t, &f, "WEB", "API")
	_click(t, &f, "Actions")
	testing.expect(t, o.menu.items[0].swatch != 0, "now they share one")
	_click(t, &f, "Ungroup 2 Groups")
	testing.expect(t, tabs_feat.tabs_manager_find_group(tm, web) == nil && tabs_feat.tabs_manager_find_group(tm, api) == nil, "both are gone")
	testing.expect_value(t, len(tm.entries), 3)
	testing.expect_value(t, _group_of(&f, one), 0)
	testing.expect_value(t, _group_of(&f, two), 0)
	testing.expect_value(t, _group_of(&f, three), ops)
	testing.expect(t, !o.multi_select)
}

@(test)
test_overview_batch_close_tabs :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	for title in ([?]string{"one", "two", "three"}) do _, _ = _add_tab(&f, title)
	for title, i in ([?]string{"one", "two", "three"}) do _ = tabs_feat.tabs_manager_set_custom_title(&f.app.tabs_mgr, i, title)
	_link_all(&f)
	o := &f.app.overview
	_open(t, &f, {level = .Tabs})

	// One dialog asks about all of them; cancelling closes none.
	_choose(t, &f, "one", "three")
	_click(t, &f, "Actions")
	_click(t, &f, "Close 2 Tabs")
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Asking)
	testing.expect_value(t, f.app.quit.count, 2)
	testing.expect(t, !o.multi_select)
	quit_dialog_handle_key(f.app, sdl3.K_ESCAPE)
	_run(t, &f)
	testing.expect_value(t, len(f.app.tabs_mgr.entries), 3)

	_choose(t, &f, "one", "three")
	_click(t, &f, "Actions")
	_click(t, &f, "Close 2 Tabs")
	quit_dialog_handle_key(f.app, sdl3.K_RETURN)
	_run(t, &f)
	_expect_titles(t, &f, "two", "New Tab")
}

@(test)
test_overview_batch_close_groups_and_items :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	web, empty := _add_group(&f, "web"), _add_group(&f, "empty")
	_, _ = _add_tab(&f, "one", web)
	_, _ = _add_tab(&f, "two", web)
	_, _ = _add_tab(&f, "loose")
	_, _ = _add_tab(&f, "stays")
	for title, i in ([?]string{"one", "two", "loose", "stays"}) do _ = tabs_feat.tabs_manager_set_custom_title(&f.app.tabs_mgr, i, title)
	_link_all(&f)
	tm := &f.app.tabs_mgr
	_open(t, &f, {level = .Groups})

	// Cancelling keeps every group, the empty one too.
	_choose(t, &f, "WEB", "EMPTY")
	_click(t, &f, "Actions")
	_click(t, &f, "Close 2 Groups")
	testing.expect_value(t, f.app.quit.count, 2)
	quit_dialog_handle_key(f.app, sdl3.K_ESCAPE)
	_run(t, &f)
	testing.expect_value(t, len(tm.entries), 4)
	testing.expect_value(t, len(tm.groups), 2)

	// Groups and tabs together: again one dialog.
	_choose(t, &f, "WEB", "loose")
	_click(t, &f, "Actions")
	_expect_menu(t, &f, "Close 2 Items")
	_click(t, &f, "Close 2 Items")
	testing.expect_value(t, f.app.quit.count, 3)
	quit_dialog_handle_key(f.app, sdl3.K_RETURN)
	_run(t, &f)
	testing.expect(t, tabs_feat.tabs_manager_find_group(tm, web) == nil, "the group went with its tabs")
	testing.expect(t, tabs_feat.tabs_manager_find_group(tm, empty) != nil, "it was not selected")
	testing.expect_value(t, len(tm.entries), 1)

	// Empty groups go at once, although the last dialog's tabs are long closed.
	other := _add_group(&f, "other")
	_run(t, &f)
	_choose(t, &f, "EMPTY", "OTHER")
	_click(t, &f, "Actions")
	_click(t, &f, "Close 2 Groups")
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Idle)
	testing.expect(t, tabs_feat.tabs_manager_find_group(tm, empty) == nil && tabs_feat.tabs_manager_find_group(tm, other) == nil)
	testing.expect_value(t, len(tm.entries), 1)
}

@(test)
test_overview_batch_background_and_popups :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	one, one_sess := _add_tab(&f, "one")
	two, two_sess := _add_tab(&f, "two")
	stays, sess := _add_tab(&f, "stays")
	for title, i in ([?]string{"one", "two", "stays"}) do _ = tabs_feat.tabs_manager_set_custom_title(&f.app.tabs_mgr, i, title)
	o := &f.app.overview

	_open(t, &f, {level = .Tabs})
	_choose(t, &f, "one", "two")
	_click(t, &f, "Actions")
	_click(t, &f, "Keep in Background")
	_expect_titles(t, &f, "stays", "New Tab")
	testing.expect(t, tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, one) < 0 && tabs_feat.tabs_manager_tab_index(&f.app.tabs_mgr, two) < 0, "both tabs are gone")
	for &p in f.app.mux.panes do testing.expect(t, p.session != one_sess && p.session != two_sess, "no pane shows their sessions")
	testing.expect(t, !o.multi_select && overview_is_open(o))

	// Popups 7 "picker", 8 "help" and 9 "log", as a program opens them: closing needs real ones.
	core_terminal.terminal_feed_string(&sess.term, "\x1b]8400;3;7;20;6;0;0;0;5;2;1;cGlja2Vy\x1b\\")
	core_terminal.terminal_feed_string(&sess.term, "\x1b]8400;3;8;20;6;0;0;0;5;2;1;aGVscA==\x1b\\")
	core_terminal.terminal_feed_string(&sess.term, "\x1b]8400;3;9;20;6;0;0;0;5;2;1;bG9n\x1b\\")
	_do(t, &f, {kind = .Show_Popups, target = {kind = .Tab, tab_id = stays}})
	_choose(t, &f, "picker", "log")
	_click(t, &f, "Actions")
	_expect_menu(t, &f, "Close 2 Popups")
	_click(t, &f, "Close 2 Popups")
	_expect_titles(t, &f, "help")
	testing.expect(t, !o.multi_select)
}

// Killing always asks, about one session at a time; keeping one ends the round.
@(test)
test_overview_batch_kill_sessions :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, _ = _add_tab(&f, "tab")
	reg := &f.app.session_reg
	for title, i in ([?]string{"build", "serve", "watch"}) {
		_ = sess_feat.session_registry_apply_row(reg, {id = u32(5 + i), state = .Running, title = title}, "", false)
	}
	_ = sess_feat.session_registry_apply_row(reg, {id = 5, state = .Running, title = "remote"}, "peer", false)
	o := &f.app.overview
	_open(t, &f, {level = .Background})

	_choose(t, &f, "remote")
	testing.expect(t, app_overview_shortcut(f.app, .Overview_Actions))
	_run(t, &f)
	testing.expect(t, !o.menu.open && o.multi_select, "a peer's program is not ended from here")

	for title in ([?]string{"build", "serve", "watch"}) do _click(t, &f, title)
	_click(t, &f, "Actions")
	_expect_menu(t, &f, "Kill 3 Sessions")
	_click(t, &f, "Kill 3 Sessions")
	testing.expect(t, !o.multi_select)
	first := f.app.quit.session_id
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Asking)
	testing.expect_value(t, f.app.quit.kind, End_Kind.Kill_Session)

	// No core runs here to take the kill, so do what it does: the session is gone.
	_ = sess_feat.session_registry_remove(reg, first, "")
	app_quit_cancel(f.app)
	_run(t, &f)
	second := f.app.quit.session_id
	testing.expect(t, f.app.quit.phase == .Asking && second != first, "the next one is asked about")

	quit_dialog_handle_key(f.app, sdl3.K_ESCAPE)
	_run(t, &f)
	testing.expect_value(t, f.app.quit.phase, Quit_Phase.Idle)
	testing.expect_value(t, len(o.batch.kills), 0)
	testing.expect_value(t, sess_feat.session_registry_count(reg), 3)
}
