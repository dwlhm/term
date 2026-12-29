package term

// Popup sessions on an app without a window or a core: real tabs, panes, layout, gui and client
// links. Nobody takes from the client's queue, so the test answers each attach itself.

import "core:strings"
import "core:testing"
import "core:time"
import "vendor:sdl3"
import contract "../../../packages/composer/backend"
import layer "../../../packages/composer/layer"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import keymap "../../../packages/keymap"
import chrome_splits "../../../packages/splits"
import proto "../../../packages/session_wire"
import ctrl_feat "../../features/control"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"

@(private = "file")
DEVICE := contract.Gpu_Device(uintptr(0x2C0))
@(private = "file")
QUEUE := contract.Gpu_Queue(uintptr(0x2C1))
@(private = "file")
WINDOW :: [2]f32{1000, 700}
@(private = "file")
OPS_BYTES :: 64 * 1024
// The session of tab 1, and that of the first popup.
@(private = "file")
SHELL :: u32(40)
@(private = "file")
HTOP :: u32(50)

@(private = "file")
Fixture :: struct {
	app:      ^Term_App,
	saved:    Saved_Backend,
	released: int,
	killed:   int,
}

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
	app.gui.cmd_center = &app.cmd_center
	app.gui.term_km = &app.km
	_ = _add_tab(f, "one", SHELL)
	_run(t, f)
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

@(private = "file")
_attached :: proc(f: ^Fixture, id: u32) -> ^sess_feat.Terminal_Session {
	sess := client_feat.client_attach(&f.app.clients.local, {id = id, size = {cols = 80, rows = 24}})
	_answer_attach(f, sess, id)
	return sess
}

@(private = "file")
_answer_attach :: proc(f: ^Fixture, sess: ^sess_feat.Terminal_Session, id: u32) {
	l := client_feat.client_link_of(&f.app.clients.local, sess)
	l.state, l.id = .Attached, id
}

// _add_tab returns the pane of a new last tab; the active tab stays.
@(private = "file")
_add_tab :: proc(f: ^Fixture, title: string, id: u32) -> u32 {
	pane_id := mux_feat.multiplexer_add_terminal_pane(&f.app.mux, _attached(f, id))
	_, idx := tabs_feat.tabs_manager_create_tab(&f.app.tabs_mgr, title, pane_id)
	_ = tabs_feat.tabs_manager_set_custom_title(&f.app.tabs_mgr, idx, title)
	app_select_tab(f.app, 0)
	return pane_id
}

@(private = "file")
_run :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	for _ in 0 ..< 32 {
		app_gui_frame(f.app)
		if !app_run_gui_actions(f.app) && app_gui_wait_ms(f.app) != 0 do return
	}
	testing.expect(t, false, "the gui comes to rest", loc = loc)
}

// _ask runs a request line as the control socket does.
@(private = "file")
_ask :: proc(t: ^testing.T, f: ^Fixture, line: string, loc := #caller_location) -> string {
	req, err := ctrl_feat.control_parse_request(line)
	testing.expectf(t, err == .None, "%q: %v", line, err, loc = loc)
	b := strings.builder_make(context.temp_allocator)
	#partial switch req.verb {
	case .Popup_New:   _ = control_op_popup_new(f.app, req.name, req.session_id, &b)
	case .Popup_Ls:    _ = control_op_popup_ls(f.app, req.json, &b)
	case .Popup_Close: _ = control_op_popup_close(f.app, req.session_id, &b)
	case:              _ = control_op_session(f.app, req, &b)
	}
	return strings.to_string(b)
}

// _open opens a popup with session id over the active tab.
@(private = "file")
_open :: proc(t: ^testing.T, f: ^Fixture, title: string, id: u32, loc := #caller_location) -> ^mux_feat.Pane_Entry {
	line := ctrl_feat.control_format_request({verb = .Popup_New, name = title, session_id = id})
	answer := _ask(t, f, line, loc)
	testing.expectf(t, strings.has_prefix(answer, "ok"), "%q", answer, loc = loc)
	// An attach that is not answered yet has no id.
	p := mux_feat.multiplexer_get_focused_pane(&f.app.mux)
	if !testing.expect(t, mux_feat.pane_is_popup_session(p), "the popup has the focus", loc = loc) do return nil
	_answer_attach(f, p.session, id)
	_run(t, f, loc)
	return _popup(f, id)
}

@(private = "file")
_popup :: proc(f: ^Fixture, id: u32) -> ^mux_feat.Pane_Entry {
	return control_shown_pane(f.app, id)
}

@(private = "file")
_focused :: proc(f: ^Fixture) -> u32 {
	p := mux_feat.multiplexer_get_focused_pane(&f.app.mux)
	if p == nil do return 0
	id, _ := client_feat.client_set_session(&f.app.clients, p.session)
	return id
}

@(private = "file")
_front :: proc(f: ^Fixture) -> u32 {
	ordered: [mux_feat.MAX_FLOATING_ORDER]^mux_feat.Pane_Entry
	n := mux_feat.multiplexer_floating_pane_order(&f.app.mux, ordered[:])
	if n == 0 do return 0
	id, _ := client_feat.client_set_session(&f.app.clients, ordered[n - 1].session)
	return id
}

// _text_at finds text in the top bar, where the chips are, or below it.
@(private = "file")
_text_at :: proc(f: ^Fixture, text: string, in_bar: bool) -> (at: [2]f32, ok: bool) {
	bar := f.app.gui.pill.pill_rect
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind != .Text || c.text != text do continue
		if (c.rect.y >= bar.y && c.rect.y + c.rect.h <= bar.y + bar.h) == in_bar do return {c.rect.x + c.rect.w / 2, c.rect.y + c.rect.h / 2}, true
	}
	return {}, false
}

@(private = "file")
_open_popup_popover :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	if f.app.gui.top_bar_popover == .Popups do return
	bar := f.app.gui.pill.pill_rect
	best: gui.Cmd
	found := false
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind != .Text || c.rect.y < bar.y || c.rect.y + c.rect.h > bar.y + bar.h do continue
		if c.rect.x >= f.app.gui.top_bar_popup_right_x - 220 && c.rect.x + c.rect.w <= f.app.gui.top_bar_popup_right_x - 24 {
			if !found || c.rect.x > best.rect.x {
				best = c
				found = true
			}
		}
	}
	if !testing.expect(t, found, "unified popup stack count badge is not on screen", loc = loc) do return
	at := [2]f32{best.rect.x + best.rect.w / 2, best.rect.y + best.rect.h / 2}
	_press(t, f, at, loc)
	_ = _send(&f.app.gui, _button(false, at.x, at.y))
	_run(t, f, loc)
}

@(private = "file")
_expect_chip :: proc(t: ^testing.T, f: ^Fixture, title: string, shown: bool, loc := #caller_location) {
	if !shown {
		bar := f.app.gui.pill.pill_rect
		has_stack := false
		for c in gui.commands(&f.app.gui.ui) {
			if c.kind == .Text && c.rect.y >= bar.y && c.rect.y + c.rect.h <= bar.y + bar.h &&
				c.rect.x >= f.app.gui.top_bar_popup_right_x - 140 && c.rect.x + c.rect.w <= f.app.gui.top_bar_popup_right_x - 24 &&
				c.text != "New Popup" {
				has_stack = true
				break
			}
		}
		testing.expectf(t, !has_stack, "chip %q expected absent", title, loc = loc)
		return
	}
	_open_popup_popover(t, f, loc)
	_, ok := _text_at(f, title, false)
	testing.expectf(t, ok, "popup %q in popover: %v, want true", title, ok, loc = loc)
	f.app.gui.top_bar_popover = .None
	_run(t, f, loc)
}

@(private = "file")
_click :: proc(t: ^testing.T, f: ^Fixture, text: string, in_bar: bool, loc := #caller_location) {
	if in_bar {
		_open_popup_popover(t, f, loc)
		bar := f.app.gui.pill.pill_rect
		cmds := gui.commands(&f.app.gui.ui)
		// Walk backwards so the floating popover (drawn on top of popup frames) matches first.
		for i := len(cmds) - 1; i >= 0; i -= 1 {
			c := cmds[i]
			if c.kind != .Text || c.text != text || c.rect.y <= bar.y + bar.h do continue
			at := [2]f32{c.rect.x + c.rect.w / 2, c.rect.y + c.rect.h / 2}
			_press(t, f, at, loc)
			_ = _send(&f.app.gui, _button(false, at.x, at.y))
			_run(t, f, loc)
			return
		}
		testing.expectf(t, false, "%q is not in popup popover", text, loc = loc)
		return
	}
	at, found := _text_at(f, text, false)
	if !testing.expectf(t, found, "%q is not on screen", text, loc = loc) do return
	_press(t, f, at, loc)
	_ = _send(&f.app.gui, _button(false, at.x, at.y))
	_run(t, f, loc)
}

@(private = "file")
_press :: proc(t: ^testing.T, f: ^Fixture, at: [2]f32, loc := #caller_location) {
	_ = _send(&f.app.gui, _motion(at.x, at.y))
	_run(t, f, loc)
	testing.expect(t, _send(&f.app.gui, _button(true, at.x, at.y)), "the gui takes the press", loc = loc)
	_run(t, f, loc)
}

@(private = "file")
_drag :: proc(t: ^testing.T, f: ^Fixture, from, by: [2]f32, loc := #caller_location) {
	_press(t, f, from, loc)
	to := from + by
	_ = _send(&f.app.gui, _motion(to.x, to.y))
	_run(t, f, loc)
	_ = _send(&f.app.gui, _button(false, to.x, to.y))
	_run(t, f, loc)
}

@(private = "file")
_near :: proc(a, b: [4]f32) -> bool {
	for v in a - b do if abs(v) > 0.01 do return false
	return true
}

@(private = "file")
_grid :: proc(p: ^mux_feat.Pane_Entry) -> [2]int {
	return {p.session.term.cols, p.session.term.rows}
}

@(test)
test_popup_new_titles_itself_after_its_command :: proc(t: ^testing.T) {
	cases := [?]struct{args, want: []string}{
		{{"new"}, {"new"}},
		{{"new", "--"}, {"new", "--"}},
		{{"new", "--", "htop", "-d", "5"}, {"new", "--title", "htop", "--", "htop", "-d", "5"}},
		{{"new", "--", "/usr/bin/top"}, {"new", "--title", "top", "--", "/usr/bin/top"}},
		{{"new", "--title", "mine", "--", "htop"}, {"new", "--title", "mine", "--", "htop"}},
		{{"new", "--", "prog", "--title", "x"}, {"new", "--title", "prog", "--", "prog", "--title", "x"}},
		{{"new", "--session", "7"}, {"new", "--session", "7"}},
	}
	for c in cases {
		got := popup_new_titled(c.args)
		same := len(got) == len(c.want)
		if same do for a, i in got do same &&= a == c.want[i]
		testing.expectf(t, same, "%v: got %v, want %v", c.args, got, c.want)
	}
}

@(test)
test_popup_new_opens_over_the_active_tab :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	p := _open(t, &f, "htop", HTOP)
	if p == nil do return

	testing.expect(t, p.is_floating && p.surface_id == 0)
	testing.expect_value(t, p.popup.tab_id, f.app.tabs_mgr.entries[0].id)
	testing.expect_value(t, mux_feat.pane_popup_title(p), "htop")
	testing.expect_value(t, len(f.app.tabs_mgr.entries), 1)
	testing.expect(t, chrome_splits.split_tree_find_leaf(f.app.tabs_mgr.entries[0].split_tree, p.id) == nil, "it is no part of the split")
	testing.expect(t, app_pane_rasterizes(f.app, p))
	_expect_chip(t, &f, "htop", true)
	_, framed := _text_at(&f, "htop", false)
	testing.expect(t, framed, "the title is on the frame too")

	// Centered, 72% of the content area, and its program has the size of the pane.
	area := layout_compute_content_area(&f.app.layout)
	testing.expect(t, abs(p.rect[2] - area[2] * 0.72) <= 1 && abs(p.rect[3] - area[3] * 0.72) <= 1)
	testing.expect(t, abs(p.rect[0] + p.rect[2] / 2 - area[0] - area[2] / 2) <= 1, "centered")
	testing.expect(t, p.rect[1] - gui_widgets.PANEL_PILL_RISE >= area[1], "below the top bar")
	testing.expect(t, _grid(p) != {80, 24}, "resized from the size of its attach")

	// The window changes its size: the popup keeps its share.
	before := _grid(p)
	f.app.layout.screen_w, f.app.layout.screen_h = 700, 500
	_ = app_sync_layout_and_winsize(f.app, false)
	p = _popup(&f, HTOP)
	area = layout_compute_content_area(&f.app.layout)
	testing.expect(t, abs(p.rect[2] - area[2] * 0.72) <= 1, "of the new window")
	testing.expect(t, _grid(p).x < before.x && _grid(p).y < before.y)

	testing.expect(t, strings.contains(_ask(t, &f, "popup new --session 50"), "already shown"))
	testing.expect_value(t, len(f.app.mux.panes), 2)
}

@(test)
test_popup_title_is_cut_at_a_rune_or_a_default :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	long := strings.concatenate({strings.repeat("a", 63, context.temp_allocator), "é"}, context.temp_allocator)
	p := _open(t, &f, long, HTOP)
	if p == nil do return
	testing.expect_value(t, mux_feat.pane_popup_title(p), long[:63])
	p = _open(t, &f, "", 51)
	if p == nil do return
	testing.expect_value(t, mux_feat.pane_popup_title(p), "Shell")
}

@(test)
test_popup_ls_and_close_over_the_control_socket :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	testing.expect_value(t, _ask(t, &f, "popup ls --json"), "ok\n[]\n")
	_ = _open(t, &f, "htop", HTOP)
	_ = _open(t, &f, "my \"logs\"", 51)
	app_minimize_popup(f.app, _popup(&f, HTOP).id)
	testing.expect_value(t, _ask(t, &f, "popup ls"), "ok\nID\tTITLE\tTAB\tSTATE\n50\thtop\t1\tminimized\n51\tmy \"logs\"\t1\tfocused\n")
	list := _ask(t, &f, "popup ls --json")
	testing.expectf(t, strings.contains(list, `"id":51`) && strings.contains(list, `my \"logs\"`), "%s", list)

	// Only a popup is closed: not a tab's pane, not a session that is not shown.
	testing.expect(t, strings.contains(_ask(t, &f, "popup close 40"), "no popup with id 40"))
	testing.expect(t, strings.contains(_ask(t, &f, "popup close 99"), "no popup with id 99"))
	testing.expect_value(t, f.released, 0)
	testing.expect(t, strings.has_prefix(_ask(t, &f, "popup close 51"), "ok"))
	testing.expect_value(t, f.killed, 1)
	testing.expect(t, _popup(&f, 51) == nil && _popup(&f, HTOP) != nil)
	testing.expect_value(t, _focused(&f), SHELL)
}

@(test)
test_popup_is_on_screen_only_with_its_tab :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_ = _add_tab(&f, "two", 41)
	p := _open(t, &f, "htop", HTOP)
	if p == nil do return
	shown := p.rect
	size := _grid(p)

	app_select_tab(f.app, 1)
	_run(t, &f)
	_ = app_sync_layout_and_winsize(f.app, false)
	p = _popup(&f, HTOP)
	testing.expect_value(t, p.rect, [4]f32{})
	testing.expect(t, !app_pane_rasterizes(f.app, p))
	testing.expect_value(t, _focused(&f), u32(41))
	_expect_chip(t, &f, "htop", false)
	testing.expect(t, _grid(p) == size && f.released == 0, "its program does not notice")

	app_select_tab(f.app, 0)
	_run(t, &f)
	_ = app_sync_layout_and_winsize(f.app, false)
	testing.expect_value(t, _popup(&f, HTOP).rect, shown)
	testing.expect_value(t, _focused(&f), HTOP)
	_expect_chip(t, &f, "htop", true)

	// The Overview lists it as a popup of its tab.
	app_overview_open_popups(f.app)
	_run(t, &f)
	testing.expect_value(t, overview_place(&f.app.overview).level, Overview_Level.Popups)
	testing.expect_value(t, len(f.app.overview.cards), 1)
}

@(test)
test_popup_drag_and_resize_reach_the_program :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	p := _open(t, &f, "htop", HTOP)
	if p == nil do return
	start, size := p.rect, _grid(p)

	props, _ := surface_view_chrome_props(p, 1)
	pill := gui_widgets.panel_pill_rect(&f.app.gui.ui, props)
	_drag(t, &f, {pill.x + 5, pill.y + pill.h / 2}, {30, 20})
	p = _popup(&f, HTOP)
	testing.expect(t, _near(p.rect, start + {30, 20, 0, 0}), "moved")
	testing.expect_value(t, _grid(p), size)

	corner := p.rect.xy + p.rect.zw - gui_widgets.PANEL_RESIZE_HANDLE / 2
	_drag(t, &f, corner, {-200, -150})
	p = _popup(&f, HTOP)
	testing.expect(t, _near(p.rect, start + {30, 20, -200, -150}), "resized, its top left corner in place")
	small := _grid(p)
	testing.expect(t, small.x < size.x && small.y < size.y, "its program has fewer cells")
	testing.expect_value(t, [2]int{p.session.term.grid.col_count, p.session.term.grid.row_count}, small)

	// Both stay through a minimize and a tab's layout.
	want := p.rect
	_click(t, &f, "htop", true)
	testing.expect_value(t, _popup(&f, HTOP).rect, [4]f32{})
	testing.expect_value(t, _grid(_popup(&f, HTOP)), small)
	_click(t, &f, "htop", true)
	testing.expect(t, _near(_popup(&f, HTOP).rect, want), "restored")
}

@(test)
test_popup_minimize_and_chip_raise_it :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_ = _open(t, &f, "htop", HTOP)
	_ = _open(t, &f, "logs", 51)
	testing.expect_value(t, _front(&f), u32(51))
	_click(t, &f, "htop", true)
	testing.expect_value(t, _front(&f), HTOP)
	testing.expect_value(t, _focused(&f), HTOP)

	app_minimize_popup(f.app, _popup(&f, 51).id)
	testing.expect_value(t, _focused(&f), HTOP) // another one had it
	_run(t, &f)
	_click(t, &f, "−", false)
	testing.expect(t, _popup(&f, HTOP).is_minimized)
	testing.expect_value(t, _focused(&f), SHELL)
	testing.expect_value(t, _front(&f), u32(0))
	testing.expect_value(t, f.released, 0)
	_expect_chip(t, &f, "htop", true)

	_click(t, &f, "logs", true)
	_click(t, &f, "htop", true)
	testing.expect(t, !_popup(&f, HTOP).is_minimized)
	testing.expect_value(t, _front(&f), HTOP)
	testing.expect_value(t, _focused(&f), HTOP)
}

@(test)
test_popup_close_and_exit_give_the_focus_back :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	// The focus was in the second pane of a split.
	tab := &app.tabs_mgr.entries[0]
	second := mux_feat.multiplexer_add_terminal_pane(&app.mux, _attached(&f, 42))
	chrome_splits.split_node_split(tab.split_tree, .Horizontal, 0.5, second, app.tabs_mgr.allocator)
	_focus_tab_pane(app, tab, second)

	_ = _open(t, &f, "htop", HTOP)
	_click(t, &f, "×", false)
	testing.expect(t, _popup(&f, HTOP) == nil)
	testing.expect_value(t, f.killed, 1)
	testing.expect_value(t, _focused(&f), u32(42))
	testing.expect_value(t, tab.active_pane_id, second)
	_expect_chip(t, &f, "htop", false)

	// Its program exits: with the focus, and later while its tab is not shown.
	_ = _add_tab(&f, "two", 41)
	_focus_tab_pane(app, &app.tabs_mgr.entries[0], second)
	for hidden in ([?]bool{false, true}) {
		p := _open(t, &f, "htop", HTOP)
		if p == nil do return
		if hidden do app_select_tab(app, 1)
		p.session.exit = proto.Exit_Msg{code = 0}
		testing.expect(t, app_reap_dead_sessions(app))
		testing.expect(t, _popup(&f, HTOP) == nil)
		testing.expect_value(t, len(app.tabs_mgr.entries), 2)
		testing.expect_value(t, app.tabs_mgr.entries[0].active_pane_id, second)
		testing.expect_value(t, _focused(&f), u32(41) if hidden else u32(42))
	}
}

@(test)
test_popup_detach_keeps_its_program :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_ = _open(t, &f, "htop", HTOP)
	testing.expect(t, app_detach_focused_pane(f.app))
	testing.expect_value(t, f.released, 1)
	testing.expect_value(t, f.killed, 0)
	testing.expect_value(t, _focused(&f), SHELL)

	_ = _open(t, &f, "htop", HTOP)
	testing.expect(t, strings.contains(_ask(t, &f, "session 50 zoom"), "cannot be zoomed"))
	testing.expect(t, strings.has_prefix(_ask(t, &f, "session 50 detach"), "ok"))
	testing.expect_value(t, f.released, 2)
	testing.expect_value(t, f.killed, 0)
	testing.expect_value(t, len(f.app.mux.panes), 1)
}

@(test)
test_popup_goes_with_its_tab :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	_ = _add_tab(&f, "two", 41)
	_ = _open(t, &f, "htop", HTOP)

	// The tab's last pane exits: its popup's program was not asked to end.
	control_shown_pane(app, SHELL).session.exit = proto.Exit_Msg{code = 0}
	testing.expect(t, app_reap_dead_sessions(app))
	testing.expect_value(t, len(app.tabs_mgr.entries), 1)
	testing.expect_value(t, len(app.mux.panes), 1)
	testing.expect_value(t, f.released, 2)
	testing.expect_value(t, f.killed, 1)
	testing.expect_value(t, _focused(&f), u32(41))

	// Closed by the user, whose dialog covers the popup too.
	_ = _add_tab(&f, "three", 43)
	_ = _open(t, &f, "htop", HTOP)
	app.quit.kind, app.quit.tab_n = .Close_Tabs, 1
	app.quit.tab_ids[0] = app.tabs_mgr.entries[0].id
	testing.expect(t, app_pane_in_end_scope(app, _popup(&f, HTOP).id))
	app.quit.kind, app.quit.tab_n = {}, 0
	app_close_tab(app, 0)
	testing.expect_value(t, len(app.mux.panes), 1)
	testing.expect_value(t, f.killed, 3)
	testing.expect_value(t, _focused(&f), u32(43))
}

@(test)
test_popup_leaves_the_split_alone :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	app := f.app
	tab := &app.tabs_mgr.entries[0]
	first := tab.active_pane_id
	second := mux_feat.multiplexer_add_terminal_pane(&app.mux, _attached(&f, 42))
	chrome_splits.split_node_split(tab.split_tree, .Horizontal, 0.5, second, app.tabs_mgr.allocator)
	_ = app_sync_layout_and_winsize(app, true)
	area := layout_compute_content_area(&app.layout)
	at := [2]f32{mux_feat.multiplexer_get_pane(&app.mux, second).rect[0], area[1] + area[3] / 2}
	_, before := _app_divider_hit(app, at.x, at.y)
	testing.expect(t, before, "the divider is there")

	p := _open(t, &f, "htop", HTOP)
	if p == nil do return
	_, under := _app_divider_hit(app, at.x, at.y)
	testing.expect(t, !under, "the popup is over it")
	_, beside := _app_divider_hit(app, at.x, area[1] + area[3] - 4)
	testing.expect(t, beside, "but not everywhere")

	app_execute_action(app, .Pane_Toggle_Zoom)
	testing.expect_value(t, app.mux.zoomed_pane_id, u32(0))
	testing.expect_value(t, app_tab_tiled_pane(app, tab), _popup(&f, HTOP).popup.return_pane_id)

	// A split from the popup divides the pane below it; no pane is lost.
	testing.expect(t, strings.has_prefix(_ask(t, &f, "session 50 split --session 43"), "ok"))
	ids := make([dynamic]u32, context.temp_allocator)
	chrome_splits.split_tree_collect_pane_ids(tab.split_tree, &ids)
	testing.expect_value(t, len(ids), 3)
	testing.expect(t, chrome_splits.split_tree_find_leaf(tab.split_tree, first) != nil)
	testing.expect(t, chrome_splits.split_tree_find_leaf(tab.split_tree, second) != nil)
}

@(test)
test_popup_covers_the_scrollbar_below_it :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	shell := control_shown_pane(f.app, SHELL)
	shell.session.term.grid.history_count = 100
	defer control_shown_pane(f.app, SHELL).session.term.grid.history_count = 0
	bar := scrollbar_geometry_for_pane(shell, 1)
	if !testing.expect(t, bar.valid) do return
	x, y := bar.track_x + 1, bar.track_y + bar.track_h / 2
	testing.expect(t, scrollbar_hit_pane(f.app, x, y) == shell)
	p := _open(t, &f, "htop", HTOP)
	if p == nil do return
	app_drag_popup(f.app, p.id, {5000, 0}, true)
	testing.expect(t, app_pane_at(f.app, x, y) == _popup(&f, HTOP), "the popup is over the scrollbar")
	testing.expect(t, scrollbar_hit_pane(f.app, x, y) == nil)
	testing.expect(t, scrollbar_hit_pane(f.app, x, bar.track_y + 1) != nil, "above the popup it is free")
}

@(test)
test_popup_keys_go_to_its_program :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_ = _open(t, &f, "htop", HTOP)
	testing.expect_value(t, _focused(&f), HTOP)
	r := _popup(&f, HTOP).rect
	x, y := r[0] + r[2] / 2, r[1] + r[3] / 2
	press := _button(true, x, y, sdl3.BUTTON_LEFT)
	testing.expect(t, !_send(&f.app.gui, press), "the terminal in the frame has the mouse")
	testing.expect(t, app_pane_at(f.app, x, y) == _popup(&f, HTOP))
}

@(test)
test_popup_dims_when_tiled_pane_focused :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_ = _open(t, &f, "htop", HTOP)
	_ = _open(t, &f, "logs", 51)
	_run(t, &f)

	// Focused on a popup -> full opacity.
	testing.expect_value(t, popup_target_opacity(&f.app.mux, false), f32(1.0))
	testing.expect_value(t, gui_host_popup_opacity(&f.app.gui), f32(1.0))

	// Switching focus to another popup keeps full opacity.
	_click(t, &f, "htop", true)
	testing.expect_value(t, _focused(&f), HTOP)
	testing.expect_value(t, popup_target_opacity(&f.app.mux, false), f32(1.0))
	testing.expect_value(t, gui_host_popup_opacity(&f.app.gui), f32(1.0))

	// Focusing the tiled shell pane dims the popup smoothly to POPUP_UNFOCUSED_OPACITY.
	shell := control_shown_pane(f.app, SHELL)
	mux_feat.multiplexer_focus_pane(&f.app.mux, shell.id)
	testing.expect_value(t, popup_target_opacity(&f.app.mux, false), POPUP_UNFOCUSED_OPACITY)
	// Peek active overrides dimming so Peek stays opaque.
	testing.expect_value(t, popup_target_opacity(&f.app.mux, true), f32(1.0))

	// Step the spring to settle.
	for _ in 0 ..< 40 {
		f.app.start_time = time.time_add(f.app.start_time, -16 * time.Millisecond)
		_ = app_gui_frame(f.app)
	}
	testing.expect(t, abs(gui_host_popup_opacity(&f.app.gui) - POPUP_UNFOCUSED_OPACITY) < 0.01, "settled at unfocused opacity")

	// Focusing a popup again brings opacity back to 1.0.
	mux_feat.multiplexer_focus_pane(&f.app.mux, _popup(&f, HTOP).id)
	for _ in 0 ..< 40 {
		f.app.start_time = time.time_add(f.app.start_time, -16 * time.Millisecond)
		_ = app_gui_frame(f.app)
	}
	testing.expect(t, abs(gui_host_popup_opacity(&f.app.gui) - 1.0) < 0.01, "restored to full opacity")
}
