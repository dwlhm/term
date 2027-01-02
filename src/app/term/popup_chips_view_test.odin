package term

// The popup chips and the bar on a popup's frame in the running app: real tabs, sessions,
// layout and gui, a GPU backend that only hands out handles.

import "core:encoding/base64"
import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"
import contract "../../../packages/composer/backend"
import layer "../../../packages/composer/layer"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import hl "../../../packages/headless"
import keymap "../../../packages/keymap"
import ss "../../../packages/state_sync"
import wire "../../../packages/state_sync/wire"
import "vendor:sdl3"
import core_terminal "../../../packages/vt"
import core_theme "../../core/theme"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

@(private = "file")
DEVICE := contract.Gpu_Device(uintptr(0x1B0))
@(private = "file")
QUEUE := contract.Gpu_Queue(uintptr(0x1B1))
@(private = "file")
WINDOW :: [2]f32{1000, 700}
@(private = "file")
RED :: gui.Color(0xE8705FFF)
@(private = "file")
CYAN :: gui.Color(0x3AA99FFF)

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
_add_tab :: proc(f: ^Fixture, title: string) -> (tab_id: u32, sess: ^sess_feat.Terminal_Session) {
	sess = sess_feat.session_create({cols = 80, rows = 24}, 0, {})
	hl.session_set_info(sess, 10, 10, "zsh", "/src/term")
	append(&f.sessions, sess)
	pane_id := mux_feat.multiplexer_add_terminal_pane(&f.app.mux, sess)
	idx: int
	tab_id, idx = tabs_feat.tabs_manager_create_tab(&f.app.tabs_mgr, title, pane_id)
	_ = tabs_feat.tabs_manager_set_custom_title(&f.app.tabs_mgr, idx, title) // the shell does not rename it
	return
}

@(private = "file")
_add_popup :: proc(sess: ^sess_feat.Terminal_Session, id: u16, title: string, visible := true, boxed := false) {
	encoded, _ := base64.encode(transmute([]u8)title, allocator = context.temp_allocator)
	// 20 by 6 cells, centered, z 5, without focus. Only a boxed one shows its title on a frame.
	core_terminal.terminal_feed_string(&sess.term, fmt.tprintf("\x1b]8400;3;%d;20;6;0;0;0;5;%d;0;%s\x1b\\", id, 1 if boxed else 0, encoded))
	core_terminal.terminal_surface_find(&sess.term, id).visible = visible
}

// _run frames the app as its loop does, until it rests. It never invalidates the gui itself,
// so what changed on screen was noticed by the host.
@(private = "file")
_run :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	for _ in 0 ..< 64 {
		app_gui_frame(f.app)
		acted := app_run_gui_actions(f.app)
		wait := app_gui_wait_ms(f.app)
		if !acted && gui_rests(f.app, wait) do return
		if !acted && wait > 0 {
			f.app.start_time = time.time_add(f.app.start_time, -time.Duration(wait) * time.Millisecond)
		}
	}
	testing.expect(t, false, "the gui comes to rest", loc = loc)
}

@(private = "file")
_text_on_screen :: proc(f: ^Fixture, text: string) -> (found: gui.Cmd, ok: bool) {
	for c in gui.commands(&f.app.gui.ui) do if _cmd_shows(c, text) do return c, true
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
	_click_rect(t, f, c.rect, loc)
}

// _popup_count is the count ("N" / "+N") in the popup pill: its rightmost text, left of the
// inline "+" button.
@(private = "file")
_popup_count :: proc(f: ^Fixture) -> (best: gui.Cmd, found: bool) {
	bar := f.app.gui.pill.pill_rect
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind != .Text || c.rect.y < bar.y || c.rect.y + c.rect.h > bar.y + bar.h do continue
		if c.rect.x >= f.app.gui.top_bar_popup_right_x - 220 && c.rect.x + c.rect.w <= f.app.gui.top_bar_popup_right_x - 24 {
			if !found || c.rect.x > best.rect.x {
				best = c
				found = true
			}
		}
	}
	return
}

// _open_popup_popover clicks the count inside the unified popup pill to open the floating
// Popup Popover (avatars themselves open their popup directly).
@(private = "file")
_open_popup_popover :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	if f.app.gui.top_bar_popover == .Popups do return
	best, found := _popup_count(f)
	if !testing.expect(t, found, "unified popup stack count badge is not on screen", loc = loc) do return
	_click_rect(t, f, best.rect, loc)
}

// _click_chip opens the unified Popup Popover and clicks the popup row labelled text.
@(private = "file")
_click_chip :: proc(t: ^testing.T, f: ^Fixture, text: string, loc := #caller_location) {
	_open_popup_popover(t, f, loc)
	bar := f.app.gui.pill.pill_rect
	cmds := gui.commands(&f.app.gui.ui)
	// Walk backwards so the floating popover (drawn on top of popup frames) matches first.
	for i := len(cmds) - 1; i >= 0; i -= 1 {
		c := cmds[i]
		if c.kind != .Text || c.text != text || c.rect.y <= bar.y + bar.h do continue
		_click_rect(t, f, c.rect, loc)
		return
	}
	testing.expectf(t, false, "no popup row %q in popover", text, loc = loc)
}

@(private = "file")
_click_rect :: proc(t: ^testing.T, f: ^Fixture, r: gui.Layout_Rect, loc := #caller_location) {
	x, y := r.x + r.w / 2, r.y + r.h / 2
	_ = _send(&f.app.gui, _motion(x, y))
	_run(t, f, loc)
	testing.expect(t, _send(&f.app.gui, _button(true, x, y)), "the gui takes the press", loc = loc)
	_run(t, f, loc)
	testing.expect(t, _send(&f.app.gui, _button(false, x, y)), "and its release", loc = loc)
	_run(t, f, loc)
}

// _open_fill is the fill behind the focused popup's avatar in the popup pill.
@(private = "file")
_open_fill :: proc(f: ^Fixture) -> (rect: gui.Layout_Rect, ok: bool) {
	bar := f.app.gui.pill.pill_rect
	for c in gui.commands(&f.app.gui.ui) {
		if c.kind != .Rect || c.color != term_popup_chips_theme(term_palette()).open_bg do continue
		if c.rect.w == c.rect.h && c.rect.x > WINDOW.x / 2 && c.rect.y >= bar.y && c.rect.y + c.rect.h <= bar.y + bar.h do return c.rect, true
	}
	return {}, false
}

@(private = "file")
_focused_surface :: proc(f: ^Fixture) -> u16 {
	p := mux_feat.multiplexer_get_focused_pane(&f.app.mux)
	return p.surface_id if p != nil else 0
}

@(test)
test_popup_chips_are_the_active_tabs_visible_popups :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, here := _add_tab(&f, "here")
	_, other := _add_tab(&f, "other")
	app_select_tab(f.app, 0)
	_run(t, &f)

	_add_popup(here, 7, "picker")
	_add_popup(here, 8, "")
	_add_popup(here, 9, "hidden", visible = false)
	_add_popup(other, 7, "élan")
	_run(t, &f)
	// Unified single popup pill shows the avatars and their count.
	_expect_text(t, &f, "P", true)
	_expect_text(t, &f, "hidden", false)
	_expect_text(t, &f, "élan", false)

	// The unified popup pill sits to the left of the global zone, level with the left pill.
	cnt, _ := _popup_count(&f)
	testing.expect_value(t, cnt.text, "2")
	testing.expect(t, cnt.rect.x > WINDOW.x / 2 && cnt.rect.x + cnt.rect.w <= f.app.gui.top_bar_popup_right_x, "at the right")
	pill := f.app.gui.pill.pill_rect
	testing.expect(t, abs(cnt.rect.y + cnt.rect.h / 2 - pill.y - pill.h / 2) <= 1, "level with the pill")

	_open_popup_popover(t, &f)
	_expect_text(t, &f, "picker", true)
	_expect_text(t, &f, "Popup", true) // one without a title

	app_select_tab(f.app, 1)
	f.app.gui.top_bar_popover = .None
	_run(t, &f)
	_expect_text(t, &f, "É", true)
	cnt, _ = _popup_count(&f)
	testing.expect_value(t, cnt.text, "1")
	_open_popup_popover(t, &f)
	_expect_text(t, &f, "picker", false)
	_expect_text(t, &f, "élan", true)

	// A popup that closes dismisses the popover and removes the stack.
	other.term.surfaces[0].visible = false
	_run(t, &f)
	_expect_text(t, &f, "élan", false)
	_expect_text(t, &f, "É", false)
}

@(test)
test_popup_chip_click_focuses_its_popup :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 7, "picker")
	_add_popup(sess, 8, "logs")
	app_select_tab(f.app, 0)
	_run(t, &f)
	testing.expect_value(t, _focused_surface(&f), u16(0))
	_, filled := _open_fill(&f)
	testing.expect(t, !filled, "no popup has focus")

	for want in ([?]struct{title, letter: string, id: u16}{{"logs", "L", 8}, {"picker", "P", 7}}) {
		_click_chip(t, &f, want.title)
		testing.expect_value(t, _focused_surface(&f), want.id)
		fill, found := _open_fill(&f)
		letter, _ := _text_on_screen(&f, want.letter)
		at := letter.rect.x + letter.rect.w / 2
		testing.expect(t, found && at > fill.x && at < fill.x + fill.w, "the focused popup's avatar is on the fill")
	}

	// A popup that closed since the click changes nothing.
	f.app.gui.popup_open = {kind = .Popup, pane_id = 999, surface_id = 7}
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))
	_run(t, &f)
	testing.expect_value(t, _focused_surface(&f), u16(7))
	testing.expect_value(t, f.app.gui.popup_open.kind, Overview_Target_Kind.None)
}

@(test)
test_popup_chips_overflow_opens_the_tabs_popup_list :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, _ = _add_tab(&f, "other")
	tab_id, sess := _add_tab(&f, "here")
	for id in u16(1) ..= 12 do _add_popup(sess, id, "a rather long popup title")
	app_select_tab(f.app, 1)
	_run(t, &f)
	_expect_text(t, &f, "a rather long popup title", false)

	// Clicking "+7" opens the floating Popup Popover; clicking "Overview" opens the Popup List Overview.
	_click(t, &f, "+7")
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.Popups)
	_click(t, &f, "Overview")
	o := &f.app.overview
	if !testing.expect(t, overview_is_open(o), "the Overview opens") do return
	testing.expect_value(t, overview_place(o).level, Overview_Level.Popups)
	testing.expect_value(t, overview_place(o).tab_id, tab_id)
	testing.expect_value(t, o.depth, 1)
	testing.expect_value(t, len(o.cards), 12)
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.None)
	_expect_text(t, &f, "+7", true) // unified top bar stays intact in Overview

	// Asked for again it stays; from another place it goes there.
	app_overview_open_popups(f.app)
	testing.expect(t, overview_is_open(o), "not a toggle")
	overview_close(o)
	app_overview_toggle(f.app, {level = .Groups})
	app_overview_open_popups(f.app)
	testing.expect_value(t, overview_place(o).level, Overview_Level.Popups)
	overview_close(o)

	// A tab without popups has no list to open.
	app_select_tab(f.app, 0)
	app_overview_open_popups(f.app)
	testing.expect(t, !overview_is_open(o), "nothing to show")
}

// The popups' terminals are drawn above the gui; without these rects they show through its panels.
@(test)
test_panels_in_front_tell_what_popups_must_leave_out :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 1, "logs")
	_add_popup(sess, 2, "picker")
	app_select_tab(f.app, 0)
	_run(t, &f)
	testing.expect_value(t, f.app.gui.popup_cuts, Popup_Cuts{})
	testing.expect_value(t, gui_host_popup_dim(&f.app.gui), 0)

	// expect_panel: the only cut is the panel that shows head.
	expect_panel :: proc(t: ^testing.T, f: ^Fixture, head: string, loc := #caller_location) {
		title, shown := _text_on_screen(f, head)
		cuts := f.app.gui.popup_cuts
		r := cuts.rects[0] / f.app.gui.density
		panel := false
		for c in gui.commands(&f.app.gui.ui) {
			if c.kind == .Rect && c.color & 0xFF == 0xFF && c.rect.w == r[2] && c.rect.x == r[0] && c.rect.y >= r[1] && c.rect.y + c.rect.h <= r[1] + r[3] do panel = true
		}
		testing.expectf(t, cuts.count == 1 && shown && panel && title.rect.y > r[1] && title.rect.x > r[0], "%q: %v is not its opaque panel", head, cuts, loc = loc)
	}
	_open_popup_popover(t, &f)
	expect_panel(t, &f, "Popups (2)")
	testing.expect_value(t, gui_host_popup_dim(&f.app.gui), 0)
	f.app.gui.top_bar_popover = .None
	gui.invalidate(&f.app.gui.ui)
	_run(t, &f)
	testing.expect_value(t, f.app.gui.popup_cuts, Popup_Cuts{})

	// A dialog takes the list's place, and the popups go dim with everything else behind it.
	scrim := f32(term_palette().scrim & 0xFF) / 255
	_open_popup_popover(t, &f)
	quit := &f.app.quit
	quit.count = 1
	quit.candidates[0].id = 42
	quit_dialog_open(&quit.dialog)
	quit.dialog.anim.t = 1
	_run(t, &f)
	expect_panel(t, &f, "Quit Term?")
	testing.expect_value(t, gui_host_popup_dim(&f.app.gui), scrim)
	quit.dialog.anim = {}
	_run(t, &f)
	testing.expect_value(t, f.app.gui.popup_cuts, Popup_Cuts{})
	testing.expect_value(t, gui_host_popup_dim(&f.app.gui), 0)

	command_center_open(&f.app.cmd_center)
	_ = command_center_update(&f.app.cmd_center, 1)
	_run(t, &f)
	expect_panel(t, &f, "Close Search")
	testing.expect_value(t, gui_host_popup_dim(&f.app.gui), scrim)
	command_center_close(&f.app.cmd_center)
	_ = command_center_update(&f.app.cmd_center, 1)
	_run(t, &f)
	testing.expect_value(t, f.app.gui.popup_cuts, Popup_Cuts{})
}

@(test)
test_popup_list_scrolls_to_the_last_popup :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	COUNT :: 20
	titles: [COUNT][8]u8
	for i in 0 ..< COUNT do _add_popup(sess, u16(i + 1), fmt.bprintf(titles[i][:], "popup%d", i + 1))
	app_select_tab(f.app, 0)
	_run(t, &f)
	_open_popup_popover(t, &f)

	head, has_head := _text_on_screen(&f, "Popups (20)")
	if !testing.expect(t, has_head, "the header is shown") do return
	// row finds the list's row named text, if its middle is inside the clip it is drawn in.
	row :: proc(f: ^Fixture, head: gui.Cmd, text: string) -> (rect: gui.Layout_Rect, seen: bool) {
		clips: [16]gui.Layout_Rect
		n := 0
		for c in gui.commands(&f.app.gui.ui) {
			#partial switch c.kind {
			case .Clip_Push:
				clips[n] = c.rect
				n += 1
			case .Clip_Pop:
				n -= 1
			case .Text:
				if c.text != text || c.rect.x < head.rect.x || n == 0 do continue
				clip, mid := clips[n - 1], c.rect.y + c.rect.h / 2
				for outer in clips[:n] do if outer.h < clip.h do clip = outer
				if mid > clip.y && mid < clip.y + clip.h do return c.rect, true
			}
		}
		return
	}
	view := new(Popup_Chips_View, context.temp_allocator)
	popup_chips_view(view, &f.app.tabs_mgr, &f.app.mux)
	testing.expect_value(t, view.count, COUNT)
	first, last := view.chips[0].label, view.chips[COUNT - 1].label

	_, first_seen := row(&f, head, first)
	_, last_seen := row(&f, head, last)
	testing.expect(t, first_seen && !last_seen, "it opens at the top")

	wheel := sdl3.Event{type = .MOUSE_WHEEL}
	wheel.wheel.mouse_x, wheel.wheel.mouse_y, wheel.wheel.y = head.rect.x + 20, head.rect.y + 120, -100
	_ = _send(&f.app.gui, _motion(wheel.wheel.mouse_x, wheel.wheel.mouse_y))
	_run(t, &f)
	_ = _send(&f.app.gui, wheel)
	_run(t, &f)
	_, first_seen = row(&f, head, first)
	last_rect: gui.Layout_Rect
	last_rect, last_seen = row(&f, head, last)
	testing.expect(t, last_seen && !first_seen, "the wheel reaches the end")
	pinned, _ := _text_on_screen(&f, "Popups (20)")
	testing.expect_value(t, pinned.rect, head.rect)

	_click_rect(t, &f, last_rect)
	testing.expect_value(t, _focused_surface(&f), view.targets[COUNT - 1].surface_id)
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.None)
	_open_popup_popover(t, &f)
	_, first_seen = row(&f, head, first)
	testing.expect(t, first_seen, "opened again, it starts at the top")
}

@(test)
test_popup_chips_hide_when_the_top_bar_is_covered :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 7, "picker")
	app_select_tab(f.app, 0)
	_run(t, &f)
	letter :: "P"
	_expect_text(t, &f, letter, true)

	// Overview keeps the unified top bar consistent (no revert to legacy single pill).
	app_overview_toggle(f.app, {level = .Tabs})
	_run(t, &f)
	_expect_text(t, &f, letter, true)
	overview_close(&f.app.overview)
	_run(t, &f)
	_expect_text(t, &f, letter, true)

	// Modal dialogs dismiss any open popup popover while keeping the top bar visually steady underneath.
	_open_popup_popover(t, &f)
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.Popups)
	f.app.takeover.anim.visible = true
	_run(t, &f)
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.None)
	_expect_text(t, &f, letter, true)
	f.app.takeover.anim = {}
	_run(t, &f)

	_open_popup_popover(t, &f)
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.Popups)
	f.app.cmd_center.visible = true
	gui_host_sync(&f.app.gui, false)
	app_gui_frame(f.app)
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.None)
	_expect_text(t, &f, letter, true)
	f.app.cmd_center.visible = false
	_run(t, &f)

	// Fullscreen with the top bar slid out hides the entire top bar including the popup pill.
	f.app.layout.is_fullscreen = true
	f.app.layout.top_bar_anim_t = 0
	_run(t, &f)
	_expect_text(t, &f, letter, false)
}

@(test)
test_popup_chips_leave_room_for_pill_and_toast :: proc(t: ^testing.T) {
	pill := gui.Layout_Rect{8, 4, 200, 30}
	right_x, max_width := popup_chips_room(1000, pill, 0)
	testing.expect_value(t, right_x, 992)
	testing.expect_value(t, max_width, 992 - 216)
	_, max_width = popup_chips_room(1000, pill, 500)
	testing.expect_value(t, max_width, 992 - 508)
	_, max_width = popup_chips_room(1000, pill, 992)
	testing.expect_value(t, max_width, 0)
	_, max_width = popup_chips_room(100, pill, 0)
	testing.expect_value(t, max_width, 0)

	// Unified popup stack leaves room for the left pills and an off-group toast.
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	here_id, sess := _add_tab(&f, "here")
	_, waiting := _add_tab(&f, "a tab with quite a long title that waits")
	g, _ := tabs_feat.tabs_manager_create_group(&f.app.tabs_mgr, "MAIN", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&f.app.tabs_mgr, here_id, g, true)
	for id in u16(1) ..= 5 do _add_popup(sess, id, "some popup")
	app_select_tab(f.app, 0)
	_run(t, &f)
	_expect_text(t, &f, "S", true)
	cnt, _ := _popup_count(&f)
	testing.expect_value(t, cnt.text, "5")
	testing.expect_value(t, f.app.gui.toast_right, 0)

	waiting.program_status.state = .Error
	_run(t, &f)
	testing.expect(t, f.app.gui.toast_right > f.app.gui.pill.pill_rect.x + f.app.gui.pill.pill_rect.w, "the toast is beside the left pills")
	avatar, stacked := _text_on_screen(&f, "S")
	testing.expect(t, stacked && avatar.rect.x > f.app.gui.toast_right, "the popup stack stays right of the toast")

	waiting.program_status = {}
	_run(t, &f)
	_expect_text(t, &f, "S", true)
}

@(test)
test_popup_panel_bar_follows_the_session :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 7, "picker", boxed = true)
	app_select_tab(f.app, 0)
	app_sync_layout_and_winsize(f.app, false)
	pane := mux_feat.multiplexer_find_surface_pane(&f.app.mux, sess, 7)
	if !testing.expect(t, pane != nil && pane.rect[2] > 0, "the popup has a pane") do return
	_run(t, &f)

	bar :: proc(f: ^Fixture, frame: gui.Layout_Rect, color: gui.Color) -> (w: f32) {
		for c in gui.commands(&f.app.gui.ui) {
			same_rgb := (u32(c.color) >> 8) == (u32(color) >> 8) && (u32(c.color) & 0xFF) > 0
			if c.kind == .Rect && same_rgb && c.rect.h == 2 && abs(c.rect.y - frame.y) <= 1 do return c.rect.w
		}
		return 0
	}
	props, _ := surface_view_chrome_props(pane, 1)
	testing.expect_value(t, props.progress_mode, gui_widgets.Panel_Progress_Mode.None)

	sess.program_status.state = .Error
	_run(t, &f)
	props, _ = surface_view_chrome_props(pane, 1)
	testing.expect_value(t, props.progress_mode, gui_widgets.Panel_Progress_Mode.Determinate)
	testing.expect_value(t, props.progress, 1)
	testing.expect_value(t, props.progress_color, RED)
	frame := props.content_rect
	testing.expect(t, abs(bar(&f, frame, RED) - frame.w) <= 1, "red over the full width")
	_expect_text(t, &f, POPUP_FAILED_LABEL, true)

	// Blocked waits for the person: neither running nor failed.
	sess.program_status.state = .Blocked
	_run(t, &f)
	testing.expect_value(t, bar(&f, frame, RED), 0)
	props, _ = surface_view_chrome_props(pane, 1)
	testing.expect_value(t, props.progress_mode, gui_widgets.Panel_Progress_Mode.None)

	// A running one never rests: the bar asks for frames.
	sess.program_status.state = .Working
	gui_host_sync(&f.app.gui, false)
	testing.expect_value(t, app_gui_wait_ms(f.app), i32(0))
	app_gui_frame(f.app)
	props, _ = surface_view_chrome_props(pane, 1)
	testing.expect_value(t, props.progress_mode, gui_widgets.Panel_Progress_Mode.Indeterminate)
	testing.expect_value(t, props.progress_color, CYAN)
	wait := app_gui_wait_ms(f.app)
	testing.expect(t, wait >= 0 && wait <= 16, "the next step of the bar is due")
}

// The card is the background of a popup's cells, so it takes the colour the program gave
// them: reverse screen (DECSCNM) swaps the defaults, OSC 11 sets its own. The gui must
// notice by itself, as only the terminal changed.
@(test)
test_popup_card_follows_the_programs_background :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 7, "picker", boxed = true)
	app_select_tab(f.app, 0)
	pane := _popup(&f, sess, 7)
	if !testing.expect(t, pane != nil && pane.rect[2] > 0, "the popup has a pane") do return

	expect_card :: proc(t: ^testing.T, f: ^Fixture, pane: ^mux_feat.Pane_Entry, want: gui.Color, loc := #caller_location) {
		_run(t, f, loc)
		props, _ := surface_view_chrome_props(pane, 1)
		frame := props.content_rect
		for c in gui.commands(&f.app.gui.ui) {
			same_rgb := (u32(c.color) >> 8) == (u32(want) >> 8) // an unfocused popup is translucent
			at_card := abs(c.rect.x - frame.x) <= 1 && abs(c.rect.y - frame.y) <= 1 && abs(c.rect.w - frame.w) <= 1 && abs(c.rect.h - frame.h) <= 1
			if c.kind == .Rect && same_rgb && at_card do return
		}
		testing.expectf(t, false, "no card of color %08x", u32(want), loc = loc)
	}
	rgb :: proc(c: [3]u8) -> gui.Color { return gui.rgba(c[0], c[1], c[2]) }
	theme := core_theme.terminal_theme
	normal := term_panel_theme(term_palette()).bg

	expect_card(t, &f, pane, normal)
	core_terminal.terminal_feed_string(&sess.term, "\x1b[?5h")
	expect_card(t, &f, pane, rgb(theme.foreground))
	core_terminal.terminal_feed_string(&sess.term, "\x1b]10;#010203\x1b\\\x1b]11;#040506\x1b\\")
	expect_card(t, &f, pane, rgb({1, 2, 3}))
	core_terminal.terminal_feed_string(&sess.term, "\x1b[?5l")
	expect_card(t, &f, pane, rgb({4, 5, 6}))
	core_terminal.terminal_feed_string(&sess.term, "\x1b]110\x1b\\\x1b]111\x1b\\")
	expect_card(t, &f, pane, normal)
}

// _popup is the pane of popup id, laid out as in the app's loop.
@(private = "file")
_popup :: proc(f: ^Fixture, sess: ^sess_feat.Terminal_Session, id: u16) -> ^mux_feat.Pane_Entry {
	_ = app_sync_layout_and_winsize(f.app, false)
	return mux_feat.multiplexer_find_surface_pane(&f.app.mux, sess, id)
}

@(private = "file")
_front_popup :: proc(f: ^Fixture) -> u16 {
	_ = app_sync_layout_and_winsize(f.app, false)
	ordered: [mux_feat.MAX_FLOATING_ORDER]^mux_feat.Pane_Entry
	n := mux_feat.multiplexer_floating_pane_order(&f.app.mux, ordered[:])
	return ordered[n - 1].surface_id if n > 0 else 0
}

// _pill_grip is a point on the pill of popup p, on no button.
@(private = "file")
_pill_grip :: proc(f: ^Fixture, p: ^mux_feat.Pane_Entry) -> [2]f32 {
	props, _ := surface_view_chrome_props(p, 1)
	pill := gui_widgets.panel_pill_rect(&f.app.gui.ui, props)
	return {pill.x + 5, pill.y + pill.h / 2}
}

@(test)
test_focused_popup_is_raised_and_stays_in_front :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 1, "one", boxed = true)
	_add_popup(sess, 2, "two", boxed = true)
	_add_popup(sess, 3, "three", boxed = true)
	core_terminal.terminal_surface_find(&sess.term, 3).z = 40
	app_select_tab(f.app, 0)
	_run(t, &f)
	testing.expect_value(t, _front_popup(&f), u16(3))

	_click_chip(t, &f, "one")
	for _ in 0 ..< 3 do testing.expect_value(t, _front_popup(&f), u16(1))
	_click_chip(t, &f, "two")
	testing.expect_value(t, _front_popup(&f), u16(2))

	// The way of the Overview, and a click on the popup itself.
	testing.expect(t, app_focus_popup(f.app, mux_feat.multiplexer_find_surface_pane(&f.app.mux, sess, 0).id, 3))
	testing.expect_value(t, _front_popup(&f), u16(3))
	_ = mux_feat.multiplexer_focus_pane(&f.app.mux, _popup(&f, sess, 1).id)
	testing.expect_value(t, _front_popup(&f), u16(1))

	// The program's own z counts again once the program changes it.
	core_terminal.terminal_surface_find(&sess.term, 1).z = -1
	testing.expect_value(t, _front_popup(&f), u16(3))
	testing.expect_value(t, _popup(&f, sess, 1).z, -1)

	// The frames are drawn in the same order: the last card belongs to the front popup.
	_run(t, &f)
	last: gui.Layout_Rect
	for c in gui.commands(&f.app.gui.ui) do if c.kind == .Rect && c.color == term_panel_theme(term_palette()).bg do last = c.rect
	front := _popup(&f, sess, 3).rect
	testing.expect(t, abs(last.x - front[0]) <= 1 && abs(last.y - front[1]) <= 1, "the front card is drawn last")
}

@(test)
test_popup_drag_moves_raises_and_clamps :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 1, "one", boxed = true)
	_add_popup(sess, 2, "two", boxed = true)
	app_select_tab(f.app, 0)
	_run(t, &f)

	// Out of the way first, so that the pill of 1 is free.
	app_drag_popup(f.app, _popup(&f, sess, 2).id, {0, 150}, true)
	testing.expect_value(t, _front_popup(&f), u16(2))
	_run(t, &f)

	start := _popup(&f, sess, 1).rect
	at := _pill_grip(&f, _popup(&f, sess, 1))
	_ = _send(&f.app.gui, _motion(at.x, at.y))
	_run(t, &f)
	testing.expect(t, _send(&f.app.gui, _button(true, at.x, at.y)), "the pill takes the press")
	_run(t, &f)
	testing.expect_value(t, _front_popup(&f), u16(1))
	testing.expect_value(t, _focused_surface(&f), u16(1))
	testing.expect_value(t, _popup(&f, sess, 1).rect, start)
	_, placed := _popup(&f, sess, 1).placed.?
	testing.expect(t, !placed, "a press alone does not place it")

	move :: proc(t: ^testing.T, f: ^Fixture, sess: ^sess_feat.Terminal_Session, to: [2]f32) -> [4]f32 {
		_ = _send(&f.app.gui, _motion(to.x, to.y))
		_run(t, f)
		return _popup(f, sess, 1).rect
	}
	testing.expect_value(t, move(t, &f, sess, at + {-60, 30}), start + {-60, 30, 0, 0})

	// Inside the window, with its pill below the top bar, wherever the pointer goes.
	area := layout_compute_content_area(&f.app.layout)
	for to in ([?][2]f32{{-5000, -5000}, {5000, 5000}, {-5000, 5000}}) {
		r := move(t, &f, sess, to)
		testing.expect(t, r[0] >= area[0] && r[0] + r[2] <= area[0] + area[2], "between the sides")
		testing.expect(t, r[1] - gui_widgets.PANEL_PILL_RISE >= area[1] && r[1] + r[3] <= area[1] + area[3], "below the top bar")
	}
	// Back from the edge it is under the pointer again, and it stays there.
	testing.expect_value(t, move(t, &f, sess, at + {40, 20}), start + {40, 20, 0, 0})
	_ = _send(&f.app.gui, _button(false, at.x + 40, at.y + 20))
	_run(t, &f)
	_ = move(t, &f, sess, {500, 600})
	testing.expect_value(t, _popup(&f, sess, 1).rect, start + {40, 20, 0, 0})

	// A second drag begins where the popup is, not where the pointer once went past the edge.
	app_drag_popup(f.app, _popup(&f, sess, 1).id, {-5000, 0}, true)
	left := _popup(&f, sess, 1).rect
	app_drag_popup(f.app, _popup(&f, sess, 1).id, {10, 0}, true)
	testing.expect_value(t, _popup(&f, sess, 1).rect, left + {10, 0, 0, 0})
}

@(test)
test_popup_title_is_on_its_pill_and_follows_the_program :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 1, "one", boxed = true)
	app_select_tab(f.app, 0)
	_ = _popup(&f, sess, 1)
	_run(t, &f)

	on_pill :: proc(f: ^Fixture, p: ^mux_feat.Pane_Entry, text: string) -> bool {
		props, _ := surface_view_chrome_props(p, 1)
		pill := gui_widgets.panel_pill_rect(&f.app.gui.ui, props)
		for c in gui.commands(&f.app.gui.ui) {
			if c.kind == .Text && c.text == text && c.rect.y >= pill.y && c.rect.y + c.rect.h <= pill.y + pill.h do return c.rect.x > pill.x
		}
		return false
	}
	testing.expect(t, on_pill(&f, _popup(&f, sess, 1), "one"), "the title")
	_add_popup(sess, 1, "new", boxed = true)
	_run(t, &f)
	testing.expect(t, on_pill(&f, _popup(&f, sess, 1), "new"), "its new title")
	testing.expect(t, !on_pill(&f, _popup(&f, sess, 1), "one"), "not the old one")
}

@(test)
test_popup_resize_grows_shrinks_raises_and_clamps :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 1, "one", boxed = true)
	_add_popup(sess, 2, "two", boxed = true)
	app_select_tab(f.app, 0)
	_run(t, &f)
	app_drag_popup(f.app, _popup(&f, sess, 2).id, {-300, 150}, true) // off the handle of 1
	_run(t, &f)
	testing.expect_value(t, _front_popup(&f), u16(2))

	start := _popup(&f, sess, 1).rect
	at := start.xy + start.zw - gui_widgets.PANEL_RESIZE_HANDLE / 2
	_ = _send(&f.app.gui, _motion(at.x, at.y))
	_run(t, &f)
	testing.expect(t, _send(&f.app.gui, _button(true, at.x, at.y)), "the handle takes the press")
	_run(t, &f)
	testing.expect_value(t, _front_popup(&f), u16(1))
	testing.expect_value(t, _focused_surface(&f), u16(1))
	testing.expect_value(t, _popup(&f, sess, 1).rect, start)
	_, sized := _popup(&f, sess, 1).sized.?
	testing.expect(t, !sized, "a press alone does not size it")

	move :: proc(t: ^testing.T, f: ^Fixture, sess: ^sess_feat.Terminal_Session, to: [2]f32) -> [4]f32 {
		_ = _send(&f.app.gui, _motion(to.x, to.y))
		_run(t, f)
		return _popup(f, sess, 1).rect
	}
	near :: proc(a, b: [4]f32) -> bool {
		for v in a - b do if abs(v) > 0.01 do return false
		return true
	}
	cells :: proc(sess: ^sess_feat.Terminal_Session) -> [2]int {
		g := &core_terminal.terminal_surface_find(&sess.term, 1).grid
		return {g.col_count, g.row_count}
	}

	// The top left corner stays, though the popup is anchored to the center.
	testing.expect(t, near(move(t, &f, sess, at + {120, 80}), start + {0, 0, 120, 80}), "grows")
	large := cells(sess)
	testing.expect(t, large.x > 20 && large.y > 6, "its program gets more cells")
	testing.expect(t, near(move(t, &f, sess, at + {60, 40}), start + {0, 0, 60, 40}), "shrinks")
	small := cells(sess)
	testing.expect(t, small.x < large.x && small.y < large.y, "and fewer")

	// The window's edges and the smallest size stop it, wherever the pointer goes.
	area := layout_compute_content_area(&f.app.layout)
	r := move(t, &f, sess, {5000, 5000})
	edge := area.xy + area.zw - POPUP_MARGIN - start.xy
	testing.expect(t, near(r, {start.x, start.y, edge.x, edge.y}), "up to the edges, without moving")
	r = move(t, &f, sess, {-5000, -5000})
	testing.expect(t, near(r, {start.x, start.y, POPUP_MIN_SIZE.x, POPUP_MIN_SIZE.y}), "down to the smallest size")

	// Back from there it is under the pointer again, and it stays so after the release.
	want := start + {0, 0, 90, 50}
	testing.expect(t, near(move(t, &f, sess, at + {90, 50}), want), "back")
	_ = _send(&f.app.gui, _button(false, at.x + 90, at.y + 50))
	_run(t, &f)
	testing.expect(t, near(move(t, &f, sess, {500, 600}), want), "released")

	// In a viewer the program's size follows the pane's. That does not change the pane again.
	s := core_terminal.terminal_surface_find(&sess.term, 1)
	s.req_w, s.req_h = s.grid.col_count, s.grid.row_count
	testing.expect(t, near(_popup(&f, sess, 1).rect, want), "no feedback")

	// It keeps its size when it is moved and minimized.
	app_drag_popup(f.app, _popup(&f, sess, 1).id, {-20, 10}, true)
	testing.expect(t, near(_popup(&f, sess, 1).rect, want + {-20, 10, 0, 0}), "moved")
	app_minimize_popup(f.app, _popup(&f, sess, 1).id)
	_ = mux_feat.multiplexer_focus_pane(&f.app.mux, _popup(&f, sess, 1).id)
	testing.expect(t, near(_popup(&f, sess, 1).rect, want + {-20, 10, 0, 0}), "restored")

	// A smaller window takes the popup along, inside its new edges.
	f.app.layout.screen_w, f.app.layout.screen_h = 260, 240
	area = layout_compute_content_area(&f.app.layout)
	r = _popup(&f, sess, 1).rect
	testing.expect(t, r.x >= area.x && r.x + r.z <= area.x + area.z, "between the sides")
	testing.expect(t, r.y - gui_widgets.PANEL_PILL_RISE >= area.y && r.y + r.w <= area.y + area.w, "below the top bar")
	f.app.layout.screen_w, f.app.layout.screen_h = WINDOW.x, WINDOW.y

	// Closed and opened again, it has the size and the place its program asks for.
	app_close_popup(f.app, mux_feat.multiplexer_find_surface_pane(&f.app.mux, sess, 0).id, 1)
	testing.expect(t, _popup(&f, sess, 1) == nil, "closed")
	_add_popup(sess, 1, "one", boxed = true)
	_ = _popup(&f, sess, 1)
	testing.expect_value(t, _popup(&f, sess, 1).rect, start)
}

@(test)
test_popup_minimize_keeps_the_chip_which_restores_it :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 1, "one", boxed = true)
	app_select_tab(f.app, 0)
	_click_after_run :: proc(t: ^testing.T, f: ^Fixture, text: string) {
		_run(t, f)
		_click_chip(t, f, text)
	}
	_click_after_run(t, &f, "one")
	shown := _popup(&f, sess, 1).rect
	testing.expect_value(t, _focused_surface(&f), u16(1))

	_click(t, &f, "−")
	testing.expect_value(t, _popup(&f, sess, 1).rect, [4]f32{})
	testing.expect_value(t, _focused_surface(&f), u16(0))
	testing.expect_value(t, _front_popup(&f), u16(0))
	_expect_text(t, &f, "−", false)
	_expect_text(t, &f, "O", true) // unified popup stack still shows avatar
	testing.expect(t, core_terminal.terminal_surface_find(&sess.term, 1).visible, "its program keeps it")

	// A late echo of the old focus does not open it.
	sess.term.focused_surface_id, sess.term.focus_requested = 1, true
	testing.expect_value(t, _popup(&f, sess, 1).rect, [4]f32{})
	testing.expect_value(t, _focused_surface(&f), u16(0))

	// Its popover row shows the status that its minimized frame cannot show.
	sess.program_status.state = .Error
	_run(t, &f)
	_open_popup_popover(t, &f)
	_expect_text(t, &f, POPUP_FAILED_LABEL, true)
	f.app.gui.top_bar_popover = .None
	sess.program_status = {}
	_run(t, &f)

	// Another popup comes up meanwhile; the chip brings the first one back in front of it.
	_add_popup(sess, 2, "two", boxed = true)
	core_terminal.terminal_surface_find(&sess.term, 2).z = 90
	testing.expect_value(t, _front_popup(&f), u16(2))
	_click_after_run(t, &f, "one")
	testing.expect_value(t, _popup(&f, sess, 1).rect, shown)
	testing.expect_value(t, _focused_surface(&f), u16(1))
	testing.expect_value(t, _front_popup(&f), u16(1))

	// The chip of the open popup puts it away again.
	_click_chip(t, &f, "one")
	testing.expect_value(t, _popup(&f, sess, 1).rect, [4]f32{})
	testing.expect_value(t, _front_popup(&f), u16(2))
}

@(test)
test_popup_close_removes_it_and_its_chip :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 1, "one", boxed = true)
	app_select_tab(f.app, 0)
	_run(t, &f)
	_click_chip(t, &f, "one")

	_click(t, &f, "×")
	testing.expect(t, _popup(&f, sess, 1) == nil, "its pane is gone")
	s := core_terminal.terminal_surface_find(&sess.term, 1)
	testing.expect(t, s == nil || !s.visible, "and its surface")
	testing.expect_value(t, _focused_surface(&f), u16(0))
	testing.expect(t, mux_feat.multiplexer_get_focused_pane(&f.app.mux) != nil, "the shell has the focus")
	_expect_text(t, &f, "one", false)
}

@(test)
test_popup_scrim_minimizes_and_leaves_the_popup_the_mouse :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 1, "one", boxed = true)
	app_select_tab(f.app, 0)
	core_terminal.terminal_surface_find(&sess.term, 1).chrome = .Modal
	r := _popup(&f, sess, 1).rect
	_run(t, &f)

	testing.expect(t, !_send(&f.app.gui, _motion(r[0] + r[2] / 2, r[1] + r[3] / 2)), "the terminal in the card has the pointer")
	x, y := f32(30), f32(600)
	testing.expect(t, _send(&f.app.gui, _motion(x, y)), "the scrim has it")
	_run(t, &f)
	_ = _send(&f.app.gui, _button(true, x, y))
	_run(t, &f)
	_ = _send(&f.app.gui, _button(false, x, y))
	_run(t, &f)
	testing.expect_value(t, _popup(&f, sess, 1).rect, [4]f32{})
	_expect_text(t, &f, "O", true)
}

// _add_toggle_popup opens a boxed 20 by 6 popup, centered, that asks for the focus.
@(private = "file")
_add_toggle_popup :: proc(sess: ^sess_feat.Terminal_Session, id: u16, title: string, resizable, accept_input: bool) {
	encoded, _ := base64.encode(transmute([]u8)title, allocator = context.temp_allocator)
	core_terminal.terminal_feed_string(&sess.term, fmt.tprintf("\x1b]8400;3;%d;20;6;0;0;0;5;1;1;%s;%d;%d\x1b\\", id, encoded, int(resizable), int(accept_input)))
}

@(test)
test_popup_without_input_shows_but_never_takes_the_focus :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	app_select_tab(f.app, 0)
	_add_toggle_popup(sess, 1, "mute", resizable = true, accept_input = false)
	_run(t, &f)
	root := mux_feat.multiplexer_find_surface_pane(&f.app.mux, sess, 0).id
	start := _popup(&f, sess, 1).rect
	testing.expect(t, start[2] > 0, "it is on screen")
	expect_root :: proc(t: ^testing.T, f: ^Fixture, root: u32, loc := #caller_location) {
		testing.expect_value(t, f.app.mux.focused_pane_id, root, loc = loc)
		testing.expect_value(t, f.app.tabs_mgr.entries[0].active_pane_id, root, loc = loc)
		testing.expect_value(t, f.sessions[0].term.focused_surface_id, u16(0), loc = loc)
	}
	expect_root(t, &f, root)

	// Its chip raises it, again and again, and never puts it away.
	_add_popup(sess, 2, "two", boxed = true)
	core_terminal.terminal_surface_find(&sess.term, 2).z = 40
	testing.expect_value(t, _front_popup(&f), u16(2))
	_run(t, &f)
	for _ in 0 ..< 2 {
		_click_chip(t, &f, "mute")
		testing.expect_value(t, _front_popup(&f), u16(1))
		expect_root(t, &f, root)
	}
	_, filled := _open_fill(&f)
	testing.expect(t, !filled, "no popup has the focus")

	// Going through the panes passes it by.
	app_cycle_tab_pane(f.app, true)
	testing.expect_value(t, _focused_surface(&f), u16(2))
	app_cycle_tab_pane(f.app, true)
	expect_root(t, &f, root)
	app_minimize_popup(f.app, _popup(&f, sess, 2).id)
	_run(t, &f)

	// Its pill still moves it.
	at := _pill_grip(&f, _popup(&f, sess, 1))
	_ = _send(&f.app.gui, _motion(at.x, at.y))
	_run(t, &f)
	testing.expect(t, _send(&f.app.gui, _button(true, at.x, at.y)), "the pill takes the press")
	_run(t, &f)
	_ = _send(&f.app.gui, _motion(at.x - 60, at.y + 30))
	_run(t, &f)
	_ = _send(&f.app.gui, _button(false, at.x - 60, at.y + 30))
	_run(t, &f)
	moved := _popup(&f, sess, 1).rect
	testing.expect_value(t, moved, start + {-60, 30, 0, 0})
	expect_root(t, &f, root)

	// So does its corner: only accept_input is off.
	app_resize_popup(f.app, _popup(&f, sess, 1).id, {80, 60}, true)
	testing.expect_value(t, _popup(&f, sess, 1).rect, moved + {0, 0, 80, 60})
	expect_root(t, &f, root)
	_run(t, &f)

	// Minimize, back by its chip, close.
	_click(t, &f, "−")
	testing.expect_value(t, _popup(&f, sess, 1).rect, [4]f32{})
	_click_chip(t, &f, "mute")
	testing.expect_value(t, _popup(&f, sess, 1).rect, moved + {0, 0, 80, 60})
	expect_root(t, &f, root)
	_click(t, &f, "×")
	testing.expect(t, _popup(&f, sess, 1) == nil, "closed")
	expect_root(t, &f, root)
}

@(test)
test_popup_that_stops_taking_input_gives_the_focus_back :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	app_select_tab(f.app, 0)
	_add_toggle_popup(sess, 1, "one", resizable = true, accept_input = true)
	_ = _popup(&f, sess, 1)
	testing.expect_value(t, _focused_surface(&f), u16(1))
	_add_toggle_popup(sess, 1, "one", resizable = true, accept_input = false)
	_ = _popup(&f, sess, 1)
	testing.expect_value(t, _focused_surface(&f), u16(0))

	// Also when the core's word on the focus does not come with it.
	_add_toggle_popup(sess, 1, "one", resizable = true, accept_input = true)
	_ = _popup(&f, sess, 1)
	testing.expect_value(t, _focused_surface(&f), u16(1))
	core_terminal.terminal_surface_find(&sess.term, 1).accept_input = false
	_ = _popup(&f, sess, 1)
	testing.expect_value(t, _focused_surface(&f), u16(0))
	testing.expect_value(t, f.app.tabs_mgr.entries[0].active_pane_id, f.app.mux.focused_pane_id)
}

@(test)
test_popup_that_is_not_resizable_keeps_its_size :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	app_select_tab(f.app, 0)
	_add_toggle_popup(sess, 1, "one", resizable = false, accept_input = true)
	_ = _popup(&f, sess, 1)
	_run(t, &f)
	start := _popup(&f, sess, 1).rect
	at := start.xy + start.zw - gui_widgets.PANEL_RESIZE_HANDLE / 2

	testing.expect(t, !_send(&f.app.gui, _motion(at.x, at.y)), "no handle: the corner is the terminal's")
	app_resize_popup(f.app, _popup(&f, sess, 1).id, {80, 60}, true)
	testing.expect_value(t, _popup(&f, sess, 1).rect, start)
	_, sized := _popup(&f, sess, 1).sized.?
	testing.expect(t, !sized, "no delta counts")
	app_drag_popup(f.app, _popup(&f, sess, 1).id, {-20, 10}, true)
	testing.expect_value(t, _popup(&f, sess, 1).rect, start + {-20, 10, 0, 0}) // it still moves
	app_drag_popup(f.app, _popup(&f, sess, 1).id, {20, -10}, true)

	// Allowed later, the handle is there without anything else asking for a frame.
	_run(t, &f)
	_add_toggle_popup(sess, 1, "one", resizable = true, accept_input = true)
	_ = _popup(&f, sess, 1)
	_run(t, &f)
	testing.expect(t, _send(&f.app.gui, _motion(at.x, at.y)), "the handle has the pointer")
	app_resize_popup(f.app, _popup(&f, sess, 1).id, {80, 60}, true)
	testing.expect_value(t, _popup(&f, sess, 1).rect, start + {0, 0, 80, 60})
}

// What the app sent to the program: keys, text, mouse and wheel, by the grid they were for.
@(private = "file")
Sent :: struct {
	root, popup: int,
}

@(private = "file")
_record_input :: proc(user: rawptr, msg: []u8) {
	sent := (^Sent)(user)
	input, grid, ok := wire.decode_input(msg)
	if !ok do return
	#partial switch _ in input {
	case ss.Surface_Input, ss.Resize_Input, ss.Focus_Input: return
	}
	if grid == 0 do sent.root += 1
	else do sent.popup += 1
}

@(test)
test_popup_content_gets_input_only_when_it_takes_it :: proc(t: ^testing.T) {
	for accept_input in ([?]bool{false, true}) {
		f: Fixture
		_setup(t, &f)
		defer _teardown(&f)
		app := f.app
		_, sess := _add_tab(&f, "here")
		sent: Sent
		sess.link.event, sess.link.user = _record_input, &sent
		sess_feat.session_enable_sync(sess)
		app_select_tab(app, 0)
		_add_toggle_popup(sess, 1, "one", resizable = true, accept_input = accept_input)
		// Both programs track the mouse.
		core_terminal.terminal_feed_string(&sess.term, "\x1b[?1000h\x1b[?1006h\x1b]8400;1;0\x07\x1b[?1000h\x1b[?1006h")
		r := _popup(&f, sess, 1).rect
		_run(t, &f)
		x, y := r[0] + r[2] / 2, r[1] + r[3] / 2
		want := u16(1) if accept_input else 0
		testing.expect_value(t, _focused_surface(&f), want)
		_ = mux_feat.multiplexer_focus_pane(&app.mux, mux_feat.multiplexer_find_surface_pane(&app.mux, sess, 0).id)
		sent = {}

		for button in ([?]u8{sdl3.BUTTON_LEFT, sdl3.BUTTON_MIDDLE}) {
			press := _button(true, x, y, button)
			testing.expect(t, !_send(&app.gui, press), "the card leaves the press to the terminal")
			app_handle_mouse_button_down(app, press.button)
			testing.expect_value(t, app.mouse.is_down, accept_input)
			testing.expect_value(t, mouse_take_ignored_press(&app.mouse, button), !accept_input)
			testing.expect(t, !mouse_take_ignored_press(&app.mouse, button), "for one release only")
			mouse_on_button_up(&app.mouse, button)
		}
		testing.expect_value(t, sent, Sent{popup = 2 if accept_input else 0})
		testing.expect_value(t, _focused_surface(&f), want)

		app_handle_mouse_wheel(app, {mouse_x = x, mouse_y = y, y = 1})
		testing.expect_value(t, sent, Sent{popup = 3 if accept_input else 0})

		// What is typed or dropped goes on to the pane that has the focus.
		app_handle_text_input(app, "x")
		app_handle_drop_file(app, {x = x, y = y, data = "/tmp/a"})
		testing.expect_value(t, sent, Sent{popup = 5} if accept_input else Sent{root = 2})

		if !accept_input { // the context menu would act on the focused pane
			app_handle_mouse_button_down(app, _button(true, x, y, sdl3.BUTTON_RIGHT).button)
			testing.expect_value(t, _focused_surface(&f), u16(0))
			testing.expect(t, mouse_take_ignored_press(&app.mouse, sdl3.BUTTON_RIGHT))
			testing.expect_value(t, sent, Sent{root = 2})
		}
	}
}

@(test)
test_popup_chips_do_not_allocate :: proc(t: ^testing.T) {
	heap, temp: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	mem.tracking_allocator_init(&temp, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&heap)
	defer mem.tracking_allocator_destroy(&temp)

	f: Fixture
	_setup(t, &f, mem.tracking_allocator(&heap))
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_, many := _add_tab(&f, "many")
	_add_popup(sess, 7, "picker", boxed = true)
	for id in u16(1) ..= 12 do _add_popup(many, id, "a rather long popup title")
	sess.program_status.state = .Error // with its bar

	for tab, shown in ([2]string{"picker", "+7"}) {
		app_select_tab(f.app, shown)
		app_sync_layout_and_winsize(f.app, false)
		_run(t, &f)
		_expect_text(t, &f, tab, true)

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
}

@(test)
test_popup_stack_avatar_direct_click_and_hover :: proc(t: ^testing.T) {
	f: Fixture
	_setup(t, &f)
	defer _teardown(&f)
	_, sess := _add_tab(&f, "here")
	_add_popup(sess, 7, "picker")
	_add_popup(sess, 8, "logs")
	app_select_tab(f.app, 0)
	_run(t, &f)

	// Hovering avatar "P" shows the popup title tooltip ("picker") so the user sees it is directly clickable.
	p_av, ok := _text_on_screen(&f, "P")
	if !testing.expect(t, ok, "picker avatar is on screen") do return
	_ = _send(&f.app.gui, _motion(p_av.rect.x + p_av.rect.w / 2, p_av.rect.y + p_av.rect.h / 2))
	_run(t, &f)
	_expect_text(t, &f, "picker", true)

	// Clicking avatar "P" opens/focuses "picker" directly without opening the popup list popover.
	_click_rect(t, &f, p_av.rect)
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.None)
	testing.expect_value(t, _focused_surface(&f), u16(7))

	// Clicking the count ("2") still opens the popup list popover.
	_open_popup_popover(t, &f)
	testing.expect_value(t, f.app.gui.top_bar_popover, Top_Bar_Popover_Kind.Popups)
}
