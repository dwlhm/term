package term

// The status line and pill of tiled panes in the running app: real tabs, sessions, layout, gui
// and config file, a GPU backend that only hands out handles.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:testing"
import "core:time"
import contract "../../../packages/composer/backend"
import layer "../../../packages/composer/layer"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import hl "../../../packages/headless"
import keymap "../../../packages/keymap"
import chrome_splits "../../../packages/splits"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

@(private = "file")
DEVICE := contract.Gpu_Device(uintptr(0x3D0))
@(private = "file")
QUEUE := contract.Gpu_Queue(uintptr(0x3D1))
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
	app:       ^Term_App,
	sessions:  [dynamic]^sess_feat.Terminal_Session,
	saved:     Saved_Backend,
	config:    string, // the file TERM_CONFIG names meanwhile
	old_env:   string,
	had_env:   bool,
}

@(private = "file")
_setup :: proc(t: ^testing.T, f: ^Fixture, allocator := context.allocator) {
	f.old_env, f.had_env = os.lookup_env("TERM_CONFIG", context.temp_allocator)
	f.config = fmt.tprintf("/tmp/test_term_pane_status-%d.json5", os.get_pid())
	testing.expect(t, os.write_entire_file(f.config, "{ font: { size: 15 } }\n") == nil)
	_ = os.set_env("TERM_CONFIG", f.config)

	f.saved = _save_backend()
	_bind_fake()
	f.app = new(Term_App)
	app := f.app
	config_init_default(&app.config)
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
	app.gui.search = &app.search
	app.gui.cmd_center = &app.cmd_center
	app.gui.term_km = &app.km
	app.gui.snapshots = &app.composer.snapshots
	app.gui.config = &app.config
}

@(private = "file")
_teardown :: proc(f: ^Fixture) {
	app := f.app
	layer.layer_pool_destroy(&app.composer.pipe.layer_pool)
	gui_host_destroy(&app.gui)
	overview_destroy(&app.overview)
	search_destroy(&app.search)
	command_center_destroy(&app.cmd_center)
	keymap.keymap_destroy(&app.km)
	sess_feat.session_registry_destroy(&app.session_reg)
	tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	delete(app.mux.panes)
	for sess in f.sessions do sess_feat.session_destroy(sess)
	delete(f.sessions)
	free(app)
	_restore_backend(f.saved)
	_ = os.remove(f.config)
	if f.had_env do _ = os.set_env("TERM_CONFIG", f.old_env)
	else do _ = os.unset_env("TERM_CONFIG")
}

@(private = "file")
_add_pane :: proc(f: ^Fixture, process: string) -> (pane_id: u32, sess: ^sess_feat.Terminal_Session) {
	sess = sess_feat.session_create({cols = 80, rows = 24}, 0, {})
	hl.session_set_info(sess, 10, 10, process, "/src/term")
	append(&f.sessions, sess)
	return mux_feat.multiplexer_add_terminal_pane(&f.app.mux, sess), sess
}

// _open puts a pane that runs process in a tab of its own, on screen.
@(private = "file")
_open :: proc(f: ^Fixture, process: string) -> (pane_id: u32, sess: ^sess_feat.Terminal_Session) {
	pane_id, sess = _add_pane(f, process)
	_, _ = tabs_feat.tabs_manager_create_tab(&f.app.tabs_mgr, "tab", pane_id)
	app_select_tab(f.app, 0)
	return
}

@(private = "file")
_split :: proc(f: ^Fixture, process: string) -> (pane_id: u32, sess: ^sess_feat.Terminal_Session) {
	pane_id, sess = _add_pane(f, process)
	_, tab := tabs_feat.tabs_manager_get_active(&f.app.tabs_mgr)
	leaf := chrome_splits.split_tree_find_leaf(tab.split_tree, tab.active_pane_id)
	_, _ = chrome_splits.split_node_split(leaf, .Horizontal, 0.5, pane_id, f.app.tabs_mgr.allocator)
	app_sync_layout_and_winsize(f.app, false)
	return
}

// _run frames the app until it rests. It never invalidates the gui, so what changed on screen
// was noticed by the host.
@(private = "file")
_run :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	for _ in 0 ..< 64 {
		app_gui_frame(f.app)
		acted := app_run_gui_actions(f.app)
		wait := app_gui_wait_ms(f.app)
		if !acted && gui_rests(f.app, wait) do return
		if !acted && wait > 0 do f.app.start_time = time.time_add(f.app.start_time, -time.Duration(wait) * time.Millisecond)
	}
	testing.expect(t, false, "the gui comes to rest", loc = loc)
}

@(private = "file")
_text :: proc(f: ^Fixture, text: string) -> (found: gui.Cmd, ok: bool) {
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Text && c.text == text do return c, true
	return {}, false
}

@(private = "file")
_expect_text :: proc(t: ^testing.T, f: ^Fixture, text: string, shown: bool, loc := #caller_location) {
	_, ok := _text(f, text)
	testing.expectf(t, ok == shown, "%q on screen: %v, want %v", text, ok, shown, loc = loc)
}

// _box_of returns the box of the pill that text is on.
@(private = "file")
_box_of :: proc(t: ^testing.T, f: ^Fixture, text: string, loc := #caller_location) -> (box: gui.Layout_Rect) {
	label, ok := _text(f, text)
	testing.expectf(t, ok, "%q is not on screen", text, loc = loc)
	p := [2]f32{label.rect.x + 1, label.rect.y + label.rect.h / 2}
	for c in gui.commands(&f.app.gui.ui) {
		r := c.rect
		if c.kind != .Rect || r.h != 28 || p.x < r.x || p.x >= r.x + r.w || p.y < r.y || p.y >= r.y + r.h do continue
		box = r
	}
	testing.expectf(t, box.h == 28, "%q is not on a pill", text, loc = loc)
	return
}

@(private = "file")
_line :: proc(f: ^Fixture, color: gui.Color) -> (rect: gui.Layout_Rect, ok: bool) {
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Rect && c.color == color && c.rect.h == 2 do return c.rect, true
	return {}, false
}

@(private = "file")
_pane_rect :: proc(f: ^Fixture, id: u32) -> gui.Layout_Rect {
	r := mux_feat.multiplexer_get_pane(&f.app.mux, id).rect
	return {r[0], r[1], r[2], r[3]}
}

@(private = "file")
_expect_corner :: proc(t: ^testing.T, area, box: gui.Layout_Rect, corner: gui_widgets.Corner, lift: f32 = 0, loc := #caller_location) {
	want := gui_widgets.corner_rect(area, {box.w, box.h}, corner, 8, lift)
	testing.expectf(t, abs(want.x - box.x) <= 1 && abs(want.y - box.y) <= 1, "%v at %v, want %v", corner, box, want, loc = loc)
}

// _drag moves the pill that text is on by the mouse to a point and drops it there.
@(private = "file")
_drag :: proc(t: ^testing.T, f: ^Fixture, text: string, to: [2]f32, loc := #caller_location) {
	box := _box_of(t, f, text, loc)
	x, y := box.x + box.w / 2, box.y + box.h / 2
	_ = _send(&f.app.gui, _motion(x, y))
	_run(t, f, loc)
	testing.expect(t, _send(&f.app.gui, _button(true, x, y)), "the gui takes the press", loc = loc)
	_run(t, f, loc)
	testing.expect(t, _send(&f.app.gui, _motion(to.x, to.y)), "and the motion", loc = loc)
	_run(t, f, loc)
	line, has_line := _line(f, RED)
	pane := mux_feat.multiplexer_get_focused_pane(&f.app.mux).rect
	testing.expect(t, has_line && line.x == pane[0] && line.y == pane[1], "the line stays at the top edge", loc = loc)
	testing.expect(t, _send(&f.app.gui, _button(false, to.x, to.y)), "and the release", loc = loc)
	_run(t, f, loc)
}

@(test)
test_pane_status_line_and_pill :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	id, sess := _open(&f, "zsh")
	_run(t, &f)
	pane := _pane_rect(&f, id)
	for color in ([?]gui.Color{RED, YELLOW, BLUE}) {
		_, line := _line(&f, color)
		testing.expect(t, !line, "an idle pane shows nothing")
	}

	sess.core = {has = true, state = .Prompt, finish_status = .Error, has_finish_code = true, finish_code = 2}
	_run(t, &f)
	line, _ := _line(&f, RED)
	testing.expect_value(t, line, gui.Layout_Rect{pane.x, pane.y, pane.w, 2})
	_expect_text(t, &f, "exit 2", true)
	_expect_corner(t, pane, _box_of(t, &f, "failed"), .Top_Right)
	sess.core.finish_code = 0 // the program itself said it failed
	_run(t, &f)
	_expect_text(t, &f, "failed", true)
	_expect_text(t, &f, "exit 0", false)

	sess.core = {has = true, state = .Blocked}
	_run(t, &f)
	line, _ = _line(&f, YELLOW)
	testing.expect_value(t, line.w, pane.w)
	needs, _ := _text(&f, "needs you")
	testing.expect_value(t, needs.color, YELLOW)

	sess.core = {}
	sess.term.progress = {state = .Normal, value = 62}
	_run(t, &f)
	line, _ = _line(&f, BLUE)
	testing.expect(t, abs(line.w - pane.w * 0.62) <= 0.5, "62% of the edge, on a whole pixel")
	percent, _ := _text(&f, "62%")
	testing.expect_value(t, percent.color, BLUE)

	sess.term.progress = {state = .Error, value = 62}
	testing.expect_value(t, pane_status(mux_feat.multiplexer_get_pane(&f.app.mux, id)), Pane_Status{kind = .Failed})
	sess.term.progress = {state = .Indeterminate}
	app_gui_frame(f.app) // it moves for as long as it runs, so it never rests
	_expect_text(t, &f, "running", true)
	sess.term.progress = {}
	_run(t, &f)
	_expect_text(t, &f, "running", false)
}

@(test)
test_status_pill_drag_is_kept_for_the_program :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	id, sess := _open(&f, "tmux")
	sess.program_status.state = .Error
	_run(t, &f)
	pane := _pane_rect(&f, id)
	_expect_corner(t, pane, _box_of(t, &f, "failed"), .Top_Right)

	left, right := pane.x + pane.w * 0.4, pane.x + pane.w * 0.6
	top, bottom := pane.y + pane.h * 0.4, pane.y + pane.h * 0.6
	Case :: struct {
		to:     [2]f32,
		corner: gui_widgets.Corner,
	}
	for c in ([?]Case{{{right, bottom}, .Bottom_Right}, {{left, bottom}, .Bottom_Left}, {{left, top}, .Top_Left}, {{right, top}, .Top_Right}}) {
		_drag(t, &f, "failed", c.to)
		_expect_corner(t, pane, _box_of(t, &f, "failed"), c.corner)
		testing.expect_value(t, status_corner_for_program(&f.app.config, "tmux"), status_corner_from_anchor(c.corner))
		saved := new(App_Config, context.temp_allocator)
		err, _ := config_load(saved)
		testing.expect_value(t, err, Config_Load_Error.None)
		testing.expect_value(t, status_corner_for_program(saved, "tmux"), status_corner_from_anchor(c.corner))
		testing.expect_value(t, saved.font.size, f32(15))
	}
	testing.expect_value(t, f.app.config.status_corner_default, Status_Corner.Top_Right)

	// Another program has its own corner, and an unknown one sets the default.
	_drag(t, &f, "failed", {left, bottom})
	hl.session_set_info(sess, 10, 10, "nvim", "/src/term")
	_run(t, &f)
	_expect_corner(t, pane, _box_of(t, &f, "failed"), .Top_Right)
	hl.session_set_info(sess, 10, 10, "", "/src/term")
	_run(t, &f)
	_drag(t, &f, "failed", {left, top})
	testing.expect_value(t, f.app.config.status_corner_default, Status_Corner.Top_Left)
	testing.expect_value(t, status_corner_for_program(&f.app.config, "tmux"), Status_Corner.Bottom_Left)
	testing.expect_value(t, f.app.config.status_corner_programs.count, 1)
}

@(test)
test_hidden_status_pill_leaves_the_line :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _open(&f, "htop")
	testing.expect(t, status_corner_set_program(&f.app.config, "htop", .Hidden))
	sess.program_status.state = .Error
	_run(t, &f)
	_expect_text(t, &f, "failed", false)
	_, line := _line(&f, RED)
	testing.expect(t, line, "the line is not hidden")
	testing.expect(t, status_corner_reset_program(&f.app.config, "htop"))
	_run(t, &f)
	_expect_text(t, &f, "failed", true)
}

@(test)
test_status_pill_stacks_on_the_zoom_pill :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	id, sess := _open(&f, "zsh")
	_, _ = _split(&f, "vim")
	f.app.config.status_corner_default = .Bottom_Right
	sess.program_status.state = .Error
	_run(t, &f)
	_expect_corner(t, _pane_rect(&f, id), _box_of(t, &f, "failed"), .Bottom_Right)

	app_execute_action(f.app, .Pane_Toggle_Zoom)
	_run(t, &f)
	pane := _pane_rect(&f, id)
	zoom, status := _box_of(t, &f, "1 of 2 panes"), _box_of(t, &f, "failed")
	_expect_corner(t, pane, zoom, .Bottom_Right)
	_expect_corner(t, pane, status, .Bottom_Right, ZOOM_PILL_H + CORNER_STACK_GAP)
	testing.expect_value(t, zoom.y - (status.y + status.h), f32(6))
	testing.expect_value(t, status.x + status.w, zoom.x + zoom.w)

	// The banner and the Find bar make room too.
	testing.expect(t, sess_feat.session_set_controller(sess, "flow", false))
	_run(t, &f)
	banner := gui.Layout_Rect{}
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Rect && c.rect.h == 28 && c.rect.y == zoom.y - 34 do banner = c.rect
	testing.expect(t, banner.w > 0, "the banner is above the Zoom Pill")
	testing.expect_value(t, _box_of(t, &f, "failed").y, zoom.y - 68)
	f.app.search.active = true
	_run(t, &f)
	testing.expect_value(t, _box_of(t, &f, "Find").y, zoom.y - 34)

	f.app.search.active = false
	f.app.config.status_corner_default = .Bottom_Left
	_run(t, &f)
	testing.expect_value(t, _box_of(t, &f, "1 of 2 panes"), zoom)
	_expect_corner(t, pane, _box_of(t, &f, "failed"), .Bottom_Left, 34) // only the banner is there
}

@(test)
test_find_bar_and_banner_follow_the_corner :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	id, sess := _open(&f, "tmux")
	f.app.search.active = true
	_run(t, &f)
	pane := _pane_rect(&f, id)
	notice: Automation_Notice
	f.app.gui.automation_notice = &notice

	Case :: struct {
		program, fallback: Status_Corner,
		want:              gui_widgets.Corner,
	}
	cases := [?]Case {
		{.Top_Right, .Bottom_Left, .Top_Right},
		{.Top_Left, .Top_Right, .Top_Left},
		{.Bottom_Left, .Top_Right, .Bottom_Left},
		{.Bottom_Right, .Top_Right, .Bottom_Right},
		{.Hidden, .Bottom_Left, .Bottom_Left},
		{.Hidden, .Hidden, .Top_Right},
	}
	for c in cases {
		testing.expect(t, status_corner_set_program(&f.app.config, "tmux", c.program))
		f.app.config.status_corner_default = c.fallback
		f.app.search.active = true
		_ = sess_feat.session_set_controller(sess, "", false)
		_run(t, &f)
		_expect_corner(t, pane, _box_of(t, &f, "Find"), c.want)

		f.app.search.active = false
		_ = sess_feat.session_set_controller(sess, "flow", false)
		_run(t, &f)
		found := false
		for cmd in gui.commands(&f.app.gui.ui) {
			if cmd.kind != .Rect || cmd.rect.h != 28 || cmd.radius != 14 do continue
			if cmd.rect.y < TOP_BAR_HEIGHT do continue // the active tab has the same shape
			found = true
			_expect_corner(t, pane, cmd.rect, c.want)
		}
		testing.expect(t, found, "the banner shows")
	}

	// The Find bar takes the place of the pill, not of the line.
	_ = sess_feat.session_set_controller(sess, "", false)
	testing.expect(t, status_corner_set_program(&f.app.config, "tmux", .Top_Left))
	sess.program_status.state = .Error
	_run(t, &f)
	_expect_corner(t, pane, _box_of(t, &f, "failed"), .Top_Left)
	f.app.search.active = true
	_run(t, &f)
	_expect_text(t, &f, "failed", false)
	_, line := _line(&f, RED)
	testing.expect(t, line, "the line stays")
}

@(test)
test_pane_status_frames_do_not_allocate :: proc(t: ^testing.T) {
	heap, temp: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	mem.tracking_allocator_init(&temp, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&heap)
	defer mem.tracking_allocator_destroy(&temp)

	f: Fixture
	_setup(t, &f, mem.tracking_allocator(&heap))
	defer _teardown(&f)
	_, failed := _open(&f, "zsh")
	_, busy := _split(&f, "make")
	testing.expect(t, status_corner_set_program(&f.app.config, "make", .Bottom_Left))
	failed.core = {has = true, state = .Prompt, finish_status = .Error, has_finish_code = true, finish_code = 2}
	busy.term.progress = {state = .Normal, value = 1}
	_run(t, &f)
	_expect_text(t, &f, "exit 2", true)
	_expect_text(t, &f, "1%", true)

	context.allocator = mem.tracking_allocator(&heap)
	context.temp_allocator = mem.tracking_allocator(&temp)
	for _ in 0 ..< 8 {
		gui.invalidate(&f.app.gui.ui)
		app_gui_frame(f.app)
	}
	heap_before, temp_before := heap.total_allocation_count, temp.total_allocation_count
	for i in 0 ..< 64 {
		busy.term.progress.value = u8(i)
		app_gui_frame(f.app)
	}
	testing.expect_value(t, heap.total_allocation_count, heap_before)
	testing.expect_value(t, temp.total_allocation_count, temp_before)
	_expect_text(t, &f, "63%", true)
}

@(test)
test_pane_hover_buttons_and_change_to_popup :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	pane1, _ := _open(&f, "zsh")

	// Single-pane tab: hovering via real SDL motion shows 2 vector buttons (Split Pane, Close),
	// not Change to Popup.
	p1 := mux_feat.multiplexer_get_pane(&f.app.mux, pane1)
	_ = _send(&f.app.gui, _motion(p1.rect[0] + 40, p1.rect[1] + 40))
	_run(t, &f)
	count_action_btns :: proc(ui: ^gui.Ui) -> (btns: [3]gui.Layout_Rect, n: int) {
		for c in gui.commands(ui) {
			if c.kind == .Rect && c.rect.w == 22 && c.rect.h == 22 && n < 3 {
				btns[n] = c.rect
				n += 1
			}
		}
		return
	}
	btns1, n1 := count_action_btns(&f.app.gui.ui)
	testing.expect_value(t, n1, 2)
	// Hovering the first button shows "Split Pane" hint.
	testing.expect(t, _send(&f.app.gui, _motion(btns1[0].x + 11, btns1[0].y + 11)))
	_run(t, &f)
	_expect_text(t, &f, "Split Pane", true)
	testing.expect(t, !app_change_pane_to_popup(f.app, pane1), "cannot detach the only tiled pane")

	// Split tab: hovering shows all three vector buttons; hovering the middle one shows
	// "Change to Popup" hint, and clicking it detaches pane2 into a popup.
	pane2, _ := _split(&f, "zsh")
	p2 := mux_feat.multiplexer_get_pane(&f.app.mux, pane2)
	_ = _send(&f.app.gui, _motion(p2.rect[0] + 40, p2.rect[1] + 40))
	_run(t, &f)
	btns, n2 := count_action_btns(&f.app.gui.ui)
	testing.expect_value(t, n2, 3)

	cx, cy := btns[1].x + 11, btns[1].y + 11
	testing.expect(t, _send(&f.app.gui, _motion(cx, cy)))
	_run(t, &f)
	_expect_text(t, &f, "Change to Popup", true)
	testing.expect(t, _send(&f.app.gui, _button(true, cx, cy)))
	_run(t, &f)
	testing.expect(t, _send(&f.app.gui, _button(false, cx, cy)))
	_run(t, &f)
	p2 = mux_feat.multiplexer_get_pane(&f.app.mux, pane2)
	testing.expect(t, mux_feat.pane_is_popup_session(p2))
	testing.expect_value(t, p2.popup.return_pane_id, pane1)
}

@(test)
test_top_bar_new_popup_button_shows_and_clicks :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, _ = _open(&f, "zsh")
	_run(t, &f)

	// At normal window width the labeled "New Popup" pill sits just left of the Ghost Flat Global Zone.
	_expect_text(t, &f, "New Popup", true)
	btn: gui.Layout_Rect
	found := false
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind == .Rect && c.rect.h == TOP_BAR_NEW_POPUP_SIZE && c.radius == TOP_BAR_NEW_POPUP_SIZE / 2 && abs(c.rect.x + c.rect.w - f.app.gui.top_bar_popup_right_x) <= 1 {
			btn = c.rect
			found = true
			break
		}
	}
	testing.expect(t, found, "New Popup pill rendered left of global zone")
	testing.expect(t, btn.w > TOP_BAR_NEW_POPUP_SIZE, "labeled pill is wider than icon-only circle")

	cx, cy := btn.x + btn.w / 2, btn.y + btn.h / 2
	testing.expect(t, _send(&f.app.gui, _motion(cx, cy)))
	_run(t, &f)

	testing.expect(t, _send(&f.app.gui, _button(true, cx, cy)))
	app_gui_frame(f.app)
	testing.expect(t, _send(&f.app.gui, _button(false, cx, cy)))
	app_gui_frame(f.app)
	testing.expect(t, f.app.gui.popup_new_clicked, "click sets popup_new_clicked for owner")
	f.app.gui.popup_new_clicked = false
}

@(test)
test_pane_notice_shows_in_status_corner_and_yields_to_failed :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	pane_id, sess := _open(&f, "zsh")

	now := time.since(f.app.start_time)
	pane_notice_set(&f.app.gui.pane_notice, pane_id, "Build", "done", now)
	_run(t, &f)
	_expect_text(t, &f, "Build", true)
	_expect_text(t, &f, "done", true)

	// Failed status takes priority over the notification.
	sess.core = {has = true, state = .Prompt, finish_status = .Error, has_finish_code = true, finish_code = 1}
	_run(t, &f)
	_expect_text(t, &f, "failed", true)
	_expect_text(t, &f, "Build", false)

	// Clearing Failed lets the notification show again; clicking its label dismisses it.
	sess.core = {}
	_run(t, &f)
	lbl, _ := _text(&f, "Build")
	cx, cy := lbl.rect.x + lbl.rect.w / 2, lbl.rect.y + lbl.rect.h / 2
	testing.expect(t, _send(&f.app.gui, _motion(cx, cy)))
	_run(t, &f)
	testing.expect(t, _send(&f.app.gui, _button(true, cx, cy)))
	_run(t, &f)
	testing.expect(t, _send(&f.app.gui, _button(false, cx, cy)))
	_run(t, &f)
	testing.expect_value(t, f.app.gui.pane_notice.pane_id, u32(0))
}
