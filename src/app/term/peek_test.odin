package term

// A peek on an app without a window or a core: real tabs, panes, gui and client links. The
// client's queue is there, but nobody takes from it, so an attach stays unanswered until the
// test answers it.

import "core:strings"
import "core:testing"
import "vendor:sdl3"
import contract "../../../packages/composer/backend"
import layer "../../../packages/composer/layer"
import "../../../packages/gui"
import keymap "../../../packages/keymap"
import proto "../../../packages/session_wire"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"

@(private = "file")
DEVICE := contract.Gpu_Device(uintptr(0xF0))
@(private = "file")
QUEUE := contract.Gpu_Queue(uintptr(0xF1))
@(private = "file")
WINDOW :: [2]f32{1000, 700}
@(private = "file")
PEEKED :: u32(5)
@(private = "file")
TAB_SESSION :: u32(40)
@(private = "file")
OPS_BYTES :: 64 * 1024

@(private = "file")
Fixture :: struct {
	app:      ^Term_App,
	saved:    Saved_Backend,
	released: int,
	killed:   int,
}

// _setup: a window with one tab and background session PEEKED, "build".
@(private = "file")
_setup :: proc(t: ^testing.T, f: ^Fixture) {
	f.saved = _save_backend()
	_bind_fake()
	f.app = new(Term_App)
	app := f.app
	app.running, app.window_visible, app.window_focused, app.role = true, true, true, .Primary
	app.window.pixel_ratio = 1
	app.clients.local.ops.buf = make([]u8, OPS_BYTES)
	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	mux_feat.multiplexer_init(&app.mux, {
		user = f,
		release = proc(user: rawptr, sess: ^sess_feat.Terminal_Session, kill: bool) {
			f := (^Fixture)(user)
			f.released += 1
			if kill do f.killed += 1
			provider := client_feat.client_set_provider(&f.app.clients)
			provider.release(provider.user, sess, kill)
		},
	})
	sess_feat.session_registry_init(&app.session_reg)
	layout_init(&app.layout)
	app.layout.screen_w, app.layout.screen_h = WINDOW.x, WINDOW.y
	mouse_init(&app.mouse, app.layout.metrics.cell_w, app.layout.metrics.cell_h, app.layout.metrics.pane_pad_x, app.layout.metrics.pane_pad_y)
	command_center_init(&app.cmd_center)
	_, km_ok := term_keymap_init(&app.km, .Mac)
	testing.expect(t, km_ok, "keymap")
	_test_view(&app.composer)

	testing.expect(t, gui_host_init(&app.gui, DEVICE, QUEUE, .BGRA8_Unorm, WINDOW, 1), "gui")
	overview_init(&app.overview)
	app.gui.overview = &app.overview
	app.gui.peek = &app.peek
	app.gui.layout = &app.layout
	app.gui.tabs = &app.tabs_mgr
	app.gui.mux = &app.mux
	app.gui.mouse = &app.mouse
	app.gui.quit = &app.quit
	app.gui.takeover = &app.takeover

	sess := client_feat.client_attach(&app.clients.local, {id = TAB_SESSION, size = {cols = 80, rows = 24}})
	_answer_attach(app, sess, TAB_SESSION)
	pane_id := mux_feat.multiplexer_add_terminal_pane(&app.mux, sess)
	_, _ = tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "tab", pane_id)
	_ = sess_feat.session_registry_apply_row(&app.session_reg, {id = PEEKED, state = .Running, title = "build"}, "", false)
}

@(private = "file")
_teardown :: proc(f: ^Fixture) {
	app := f.app
	mux_feat.multiplexer_destroy(&app.mux, false)
	delete(app.clients.local.ops.buf)
	layer.layer_pool_destroy(&app.composer.pipe.layer_pool)
	gui_host_destroy(&app.gui)
	overview_destroy(&app.overview)
	command_center_destroy(&app.cmd_center)
	keymap.keymap_destroy(&app.km)
	sess_feat.session_registry_destroy(&app.session_reg)
	tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	free(app)
	_restore_backend(f.saved)
}

// _answer_attach is the core's answer to the attach of sess.
@(private = "file")
_answer_attach :: proc(app: ^Term_App, sess: ^sess_feat.Terminal_Session, id: u32) {
	l := client_feat.client_link_of(&app.clients.local, sess)
	l.state, l.id = .Attached, id
}

@(private = "file")
_run :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	for _ in 0 ..< 16 {
		app_gui_frame(f.app)
		if !app_run_gui_actions(f.app) && app_gui_wait_ms(f.app) != 0 do return
	}
	testing.expect(t, false, "the gui comes to rest", loc = loc)
}

// _peek opens the peek as a click on the card does, and answers its attach.
@(private = "file")
_peek :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) -> ^mux_feat.Pane_Entry {
	app := f.app
	if !overview_is_open(&app.overview) do app_overview_toggle(app, {level = .Background})
	_run(t, f, loc)
	app.overview.pending = {kind = .Activate, target = {kind = .Session, session_id = PEEKED}}
	_run(t, f, loc)
	if !testing.expect(t, app.peek.active, "the card opens a peek", loc = loc) do return nil
	pane := mux_feat.multiplexer_get_pane(&app.mux, app.peek.pane_id)
	if !testing.expect(t, pane != nil && pane.session != nil, "with a pane", loc = loc) do return nil
	_answer_attach(app, pane.session, PEEKED)
	return pane
}

@(private = "file")
_click_at :: proc(t: ^testing.T, f: ^Fixture, x, y: f32, loc := #caller_location) {
	_ = _send(&f.app.gui, _motion(x, y))
	_run(t, f, loc)
	testing.expect(t, _send(&f.app.gui, _button(true, x, y)), "the gui takes the press", loc = loc)
	_run(t, f, loc)
	_ = _send(&f.app.gui, _button(false, x, y))
	_run(t, f, loc)
}

@(private = "file")
_click :: proc(t: ^testing.T, f: ^Fixture, text: string, loc := #caller_location) {
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Text && c.text == text {
		_click_at(t, f, c.rect.x + c.rect.w / 2, c.rect.y + c.rect.h / 2, loc)
		return
	}
	testing.expectf(t, false, "%q is not on screen", text, loc = loc)
}

@(private = "file")
_on_screen :: proc(f: ^Fixture, text: string) -> bool {
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Text && c.text == text do return true
	return false
}

// _expect_background: no peek, its session let go of but not ended, nothing else changed.
@(private = "file")
_expect_background :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	app := f.app
	testing.expect(t, !app.peek.active, "no peek", loc = loc)
	testing.expect_value(t, len(app.mux.panes), 1, loc)
	testing.expect_value(t, len(app.tabs_mgr.entries), 1, loc)
	testing.expect_value(t, f.released, 1, loc)
	testing.expect_value(t, f.killed, 0, loc)
}

@(test)
test_peek_opens_and_goes_back_to_the_background :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	tab_pane := app.mux.focused_pane_id
	pane := _peek(t, &f)
	if pane == nil do return

	testing.expect(t, overview_is_open(&app.overview), "the Overview stays below")
	testing.expect(t, pane.is_floating && pane.surface_id == 0)
	testing.expect_value(t, app.mux.focused_pane_id, pane.id)
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect_value(t, app.tabs_mgr.entries[0].active_pane_id, tab_pane)
	testing.expect(t, _on_screen(&f, "build") && _on_screen(&f, "Background"), "the header")
	buf: [32]u8
	close_key := keymap.sequence_format({chords = {0 = PEEK_CLOSE_CHORD}, len = 1}, TERM_HOST_PLATFORM, buf[:])
	testing.expect(t, _on_screen(&f, close_key), close_key)

	// Layout keeps the pane in the sheet, which follows the window.
	c := peek_geometry(&app.layout, 1).content
	testing.expect_value(t, pane.rect, [4]f32{c.x, c.y, c.w, c.h})
	app.layout.screen_w, app.layout.screen_h = 800, 500
	app_sync_layout_and_winsize(app, false)
	smaller := peek_geometry(&app.layout, 1).content
	testing.expect(t, smaller.w < c.w && smaller.h < c.h)
	testing.expect_value(t, pane.rect, [4]f32{smaller.x, smaller.y, smaller.w, smaller.h})
	cols := int((smaller.w - 2 * app.layout.metrics.pane_pad_x + 0.5) / app.layout.metrics.cell_w)
	testing.expect_value(t, pane.session.term.cols, cols)

	app_peek_close(app)
	_expect_background(t, &f)
	testing.expect(t, app.overview.stale, "the cards are made again")
	testing.expect_value(t, app.mux.focused_pane_id, tab_pane)
	testing.expect(t, sess_feat.session_registry_find(&app.session_reg, PEEKED, "") != nil, "still listed")
	_run(t, &f)
	testing.expect(t, overview_is_open(&app.overview), "back on the cards")
	app_peek_close(app) // nothing to close
	testing.expect_value(t, f.released, 1)
}

@(test)
test_peek_does_not_open_without_a_session :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	_ = sess_feat.session_registry_apply_row(&app.session_reg, {id = 6, state = .Exit, title = "gone"}, "", false)
	testing.expect(t, !app_peek_open(app, 99, ""), "unknown")
	testing.expect(t, !app_peek_open(app, 6, ""), "ended")
	testing.expect(t, !app_peek_open(app, PEEKED, "box"), "another machine's id")
	app.quit.phase = .Waiting
	testing.expect(t, !app_peek_open(app, PEEKED, ""), "Term is quitting, which ends what it shows")
	app.quit.phase = .Idle
	testing.expect(t, !app.peek.active)
	testing.expect_value(t, len(app.mux.panes), 1)
}

@(test)
test_peek_promotes_to_a_tab :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	pane := _peek(t, &f)
	if pane == nil do return
	pane_id, sess := pane.id, pane.session

	_click(t, &f, "Open in Tab")
	testing.expect(t, !app.peek.active && !overview_is_open(&app.overview), "the tab is what is shown")
	testing.expect_value(t, f.released, 0)
	testing.expect_value(t, len(app.tabs_mgr.entries), 2)
	_, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	testing.expect_value(t, tab.active_pane_id, pane_id)
	promoted := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	testing.expect(t, promoted.session == sess && !promoted.is_floating, "the same session in the same pane")
	area := layout_compute_content_area(&app.layout)
	testing.expect_value(t, promoted.rect[2], area[2])
	testing.expect_value(t, app.mux.focused_pane_id, pane_id)
	testing.expect(t, sess_feat.session_registry_find(&app.session_reg, PEEKED, "") == nil, "not in the background any more")
}

@(test)
test_peek_keys_are_the_terminals :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	h := &app.gui
	app_overview_toggle(app, {level = .Background})
	_run(t, &f)

	// Enter opens it. Still held down, it does not type into the program.
	enter := _key(true, sdl3.K_RETURN, .RETURN)
	testing.expect(t, _send(h, enter), "Enter is the Overview's")
	_run(t, &f)
	if !testing.expect(t, app.peek.active, "Enter peeks") do return
	pane := mux_feat.multiplexer_get_pane(&app.mux, app.peek.pane_id)
	_answer_attach(app, pane.session, PEEKED)
	enter.key.repeat = true
	testing.expect(t, _send(h, enter), "its repeats are swallowed")
	testing.expect(t, _send(h, _key(false, sdl3.K_RETURN, .RETURN)), "and so is its release")
	testing.expect(t, !_send(h, _key(true, sdl3.K_RETURN, .RETURN)), "the next Enter is the program's")

	testing.expect(t, !_send(h, _text("x")), "text is the program's")
	escape := _key(true, sdl3.K_ESCAPE, .ESCAPE)
	testing.expect(t, !_send(h, escape), "Escape too")
	queued := app.clients.local.ops.len
	app_handle_key_down(app, escape.key)
	testing.expect(t, app.peek.active, "Escape does not close it")
	testing.expect(t, app.clients.local.ops.len > queued, "it goes to the program")

	shift_escape := _key(true, sdl3.K_ESCAPE, .ESCAPE, sdl3.KMOD_LSHIFT)
	testing.expect(t, !_send(h, shift_escape))
	app_handle_key_down(app, shift_escape.key)
	_expect_background(t, &f)
	_run(t, &f)
	testing.expect(t, gui_host_takes_keys(h), "the keys are the Overview's again")
}

@(test)
test_peek_pointer :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	h := &app.gui
	pane := _peek(t, &f)
	if pane == nil do return
	geo := peek_geometry(&app.layout, 1)
	inside := [2]f32{geo.content.x + 50, geo.content.y + 50}

	testing.expect(t, !_send(h, _motion(inside.x, inside.y)), "motion on the terminal")
	press := _button(true, inside.x, inside.y)
	testing.expect(t, !_send(h, press), "a press on it")
	app_handle_mouse_button_down(app, press.button)
	testing.expect(t, app.mouse.is_down, "starts a selection there")
	testing.expect(t, app.tabs_mgr.entries[0].active_pane_id != pane.id, "the tab keeps its own active pane")
	testing.expect(t, !_send(h, _button(false, inside.x, inside.y)))
	mouse_on_button_up(&app.mouse, sdl3.BUTTON_LEFT)
	wheel: sdl3.Event
	wheel.type = .MOUSE_WHEEL
	wheel.wheel.mouse_x, wheel.wheel.mouse_y, wheel.wheel.y = inside.x, inside.y, 1
	testing.expect(t, !_send(h, wheel), "the wheel scrolls it")
	_run(t, &f)
	testing.expect(t, app.peek.active)

	// The tab below cannot be reached beside the sheet, although it is there.
	testing.expect(t, mux_feat.multiplexer_pane_at(&app.mux, 20, 300) != nil)
	testing.expect(t, app_pane_at(app, 20, 300) == nil)
	testing.expect(t, app_pane_at(app, inside.x, inside.y) == pane)

	_click_at(t, &f, geo.sheet.x + 60, geo.sheet.y + PEEK_HEADER_H / 2)
	_click_at(t, &f, geo.sheet.x + 4, geo.sheet.y + geo.sheet.h / 2)
	testing.expect(t, app.peek.active, "the header and the edge of the sheet close nothing")

	second := _button(true, 20, 300)
	second.button.clicks = 2
	_ = _send(h, second)
	_run(t, &f)
	second = _button(false, 20, 300)
	second.button.clicks = 2
	_ = _send(h, second)
	_run(t, &f)
	testing.expect(t, app.peek.active, "nor does the end of a double click on the card")

	_click_at(t, &f, 20, 300)
	_expect_background(t, &f)

	f.released = 0
	if _peek(t, &f) == nil do return
	_click(t, &f, "Done")
	_expect_background(t, &f)
}

@(test)
test_peek_ends_with_its_program :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	tab_pane := app.mux.focused_pane_id
	pane := _peek(t, &f)
	if pane == nil do return
	testing.expect(t, !app_reap_dead_sessions(app), "alive")
	pane.session.exit = proto.Exit_Msg{}
	testing.expect(t, app_reap_dead_sessions(app))
	_expect_background(t, &f)
	testing.expect_value(t, app.mux.focused_pane_id, tab_pane)
	testing.expect(t, overview_is_open(&app.overview))
}

// Whatever moves on ends the peek, and never its program.
@(test)
test_peek_makes_way :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	tab_pane := app.mux.focused_pane_id

	// A tab shown from outside keeps the focus it got.
	if _peek(t, &f) == nil do return
	app_select_tab(app, 0)
	_run(t, &f)
	_expect_background(t, &f)
	testing.expect_value(t, app.mux.focused_pane_id, tab_pane)

	f.released = 0
	if _peek(t, &f) == nil do return
	overview_close(&app.overview)
	_run(t, &f)
	_expect_background(t, &f)

	// What acts on panes and tabs does nothing; the Overview's shortcuts are run by it.
	f.released = 0
	if _peek(t, &f) == nil do return
	for act in ([?]Action_Id{.Pane_Close, .Pane_Split_Right, .Tab_Close, .Tab_Detach, .Pane_Toggle_Zoom, .Search_Toggle}) {
		app_execute_action(app, act)
		testing.expectf(t, app.peek.active && app.quit.phase == .Idle && len(app.mux.panes) == 2, "%v", act)
	}
	app_execute_action(app, .Command_Center_Toggle)
	_expect_background(t, &f)
	testing.expect(t, app.cmd_center.visible && !overview_is_open(&app.overview))
	command_center_close(&app.cmd_center)

	// The CLI finds a background session, not one in no tab.
	f.released = 0
	if _peek(t, &f) == nil do return
	reply := strings.builder_make(context.temp_allocator)
	testing.expect(t, !control_op_session(app, {verb = .Session_Focus, session_id = PEEKED}, &reply))
	testing.expect(t, strings.contains(strings.to_string(reply), "not shown in this window"), strings.to_string(reply))
	_expect_background(t, &f)

	f.released = 0
	if _peek(t, &f) == nil do return
	app_request_quit_flow(app)
	_expect_background(t, &f)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Waiting)
}

@(test)
test_peek_under_a_dialog :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	if _peek(t, &f) == nil do return
	testing.expect(t, gui_host_peek_in_front(&app.gui))
	modal_anim_open(&app.takeover.anim)
	testing.expect(t, !gui_host_peek_in_front(&app.gui), "the dialog is")
	_run(t, &f)
	app_handle_key_down(app, _key(true, sdl3.K_ESCAPE, .ESCAPE, sdl3.KMOD_LSHIFT).key)
	testing.expect(t, app.peek.active, "Escape was the dialog's")
}

@(test)
test_peek_alone_on_the_floating_layer :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	pane := _peek(t, &f)
	if pane == nil do return
	tab_pane := app.mux.panes[0]
	popup := tab_pane
	popup.id, popup.surface_id, popup.is_floating = 900, 7, true
	testing.expect(t, app_pane_rasterizes(app, pane))
	testing.expect(t, app_pane_rasterizes(app, &tab_pane), "the tab is still drawn below")
	testing.expect(t, !app_pane_rasterizes(app, &popup), "its popups are not")
	app_peek_close(app)
	testing.expect(t, app_pane_rasterizes(app, &popup))

	wants := [?]App_Layer_Want{{pane_id = 1}, {pane_id = 2, floating = true}, {pane_id = 3}}
	testing.expect_value(t, app_layer_wants_drop_floating(wants[:]), 2)
	testing.expect(t, wants[0].pane_id == 1 && wants[1].pane_id == 3)

	// Under a popover only the floating ones that touch it go.
	some := [?]App_Layer_Want{
		{pane_id = 1, rect = {0, 0, 50, 50}},
		{pane_id = 2, rect = {0, 0, 50, 50}, floating = true},
		{pane_id = 3, rect = {60, 0, 50, 50}, floating = true}, // its edge meets the popover's
	}
	testing.expect_value(t, app_layer_wants_drop_floating(some[:], [4]f32{40, 40, 20, 20}), 2)
	testing.expect(t, some[0].pane_id == 1 && some[1].pane_id == 3)
}

@(test)
test_peek_scrollbar_beside_the_terminal :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	pane := _peek(t, &f)
	if pane == nil do return
	pane.session.term.grid.history_count = 100
	bar := peek_scrollbar_geometry(pane, 1)
	if !testing.expect(t, bar.valid) do return
	x, y := bar.track_x + 1, bar.track_y + 1
	testing.expect(t, x > pane.rect[0] + pane.rect[2], "the terminal does not cover it")
	testing.expect(t, scrollbar_hit_pane(app, x, y) == pane)
	testing.expect(t, !_send(&app.gui, _button(true, x, y)), "the press is the scrollbar's")
	pane.session.term.grid.history_count = 0
}

@(test)
test_peek_geometry_stays_in_the_window :: proc(t: ^testing.T) {
	l: Layout_State
	layout_init(&l, 2)
	for size in ([?][2]f32{{2560, 1600}, {1000, 700}, {400, 300}, {120, 80}, {0, 0}}) {
		l.screen_w, l.screen_h = size.x, size.y
		for fullscreen in ([?]bool{false, true}) {
			l.is_fullscreen = fullscreen
			geo := peek_geometry(&l, 2)
			s, c := geo.sheet, geo.content
			testing.expectf(t, s.w >= 0 && s.h >= 0 && c.w >= 0 && c.h >= 0, "%v: %v", size, geo)
			if size.x < 400 do continue // no room for a sheet
			top := f32(0) if fullscreen else l.metrics.top_bar_height / 2
			testing.expectf(t, s.x > 0 && s.x + s.w < size.x / 2 && s.y > top && s.y + s.h < size.y / 2, "%v: %v", size, geo)
			testing.expectf(t, c.y >= s.y + PEEK_HEADER_H && c.x + c.w < s.x + s.w && c.y + c.h < s.y + s.h, "%v: %v", size, geo)
		}
	}
	testing.expect_value(t, peek_geometry(nil, 1), Peek_Geometry{})
}

// The other way to a tab, straight from the card's menu.
@(test)
test_peek_session_menu :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	app_overview_toggle(app, {level = .Background})
	_run(t, &f)
	m := &app.overview.menu
	target := Overview_Target{kind = .Session, session_id = PEEKED}
	overview_menu_open(&app.overview, target, {})
	_run(t, &f)
	if !testing.expect_value(t, m.item_count, 4) do return
	testing.expect_value(t, m.items[0].label, "Peek")
	testing.expect_value(t, m.items[0].shortcut, "↵")
	testing.expect_value(t, m.items[1].label, "Open in Tab")
	testing.expect(t, m.items[3].label == "Kill Session" && m.items[3].danger)

	m.pending_cmd = m.items[0].id
	_run(t, &f)
	testing.expect(t, app.peek.active, "Peek")
	app_peek_close(app)

	overview_menu_open(&app.overview, target, {})
	_run(t, &f)
	m.pending_cmd = m.items[1].id
	_run(t, &f)
	testing.expect(t, !app.peek.active && !overview_is_open(&app.overview), "Open in Tab")
	testing.expect_value(t, len(app.tabs_mgr.entries), 2)
}
