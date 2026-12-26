package term

// The window's side of automation (a program's lease): the pane banner, the
// held-input warning and the takeover confirmation.

import "core:testing"
import "vendor:sdl3"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import keymap "../../../packages/keymap"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

@(private = "file")
_layout :: proc() -> (layout: Layout_State) {
	layout_init(&layout, 2.0, 8, 8, 1.0)
	layout.screen_w, layout.screen_h = 2560, 1600
	return
}

@(test)
test_takeover_shortcut_and_catalog :: proc(t: ^testing.T) {
	km: keymap.Keymap
	_, ok_init := term_keymap_init(&km, .Mac)
	testing.expect(t, ok_init, "Mac keymap must build")
	defer keymap.keymap_destroy(&km)
	r: keymap.Resolver
	path_buf: [3]keymap.Scope
	path := term_focus_path(false, &path_buf)

	res := keymap.resolve(&km, &r, path, key_event_from_sdl({key = sdl3.K_PERIOD, mod = sdl3.KMOD_GUI | sdl3.KMOD_SHIFT, down = true}))
	act, ok := command_to_action(res.command)
	testing.expect(t, res.kind == .Command && ok && act == .Automation_Takeover, "⇧⌘. takes over")
	// what macOS delivered in a real run (TERM_DEBUG_KEYS=1): key 0x2e, mod RGUI|RSHIFT
	res = keymap.resolve(&km, &r, path, key_event_from_sdl({key = sdl3.Keycode(0x2e), mod = transmute(sdl3.Keymod)u16(0x802), down = true}))
	act, ok = command_to_action(res.command)
	testing.expect(t, res.kind == .Command && ok && act == .Automation_Takeover, "right-hand ⇧⌘. too")
	m, listed := action_get_metadata(.Automation_Takeover)
	testing.expect(t, listed && m.category == .Sessions, "the Command Center lists it")
}

@(test)
test_banner_only_on_controlled_panes :: proc(t: ^testing.T) {
	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = proc(_: rawptr, s: string, sz: f32) -> [2]f32 { return {f32(len(s)) * 7, sz * 1.2} }
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	sess := new(sess_feat.Terminal_Session)
	defer free(sess)
	pane := mux_feat.Pane_Entry{session = sess, rect = {0, 0, 1200, 800}}
	text_buf: [192]u8

	_, ok0 := automation_banner_props(&pane, nil, 2.0, &text_buf)
	testing.expect(t, !ok0) // nobody drives it
	testing.expect(t, sess_feat.session_set_controller(sess, "flow.lua:commit", false), "a row names the controller")
	testing.expect(t, !sess_feat.session_set_controller(sess, "flow.lua:commit", false), "the same row changes nothing")
	bp1, ok1 := automation_banner_props(&pane, nil, 2.0, &text_buf)
	testing.expect(t, ok1)
	gui.frame_begin(&u, 1280, 800, 0)
	box1, vis1 := gui_widgets.banner(&u, bp1)
	gui.frame_end(&u)
	testing.expect(t, vis1)
	testing.expect(t, len(gui.commands(&u)) > 0, "a controlled pane shows who drives it")
	testing.expect(t, box1.x >= bp1.bounds.x && box1.x + box1.w <= bp1.bounds.x + bp1.bounds.w && box1.y >= bp1.bounds.y, "the banner stays inside its pane")

	tiny := mux_feat.Pane_Entry{session = sess, rect = {0, 0, 60, 40}}
	gui.frame_begin(&u, 1280, 800, 0)
	vis2 := false
	if bp2, ok2 := automation_banner_props(&tiny, nil, 2.0, &text_buf); ok2 {
		_, vis2 = gui_widgets.banner(&u, bp2)
	}
	gui.frame_end(&u)
	testing.expect(t, !vis2, "no room: nothing rather than a clipped pill")
}

@(test)
test_held_notice_follows_typing_into_a_held_session :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	sess := new(sess_feat.Terminal_Session)
	defer free(sess)
	app_automation_note_input(app, sess)
	testing.expect(t, !automation_notice_active(app.automation_notice, sess), "no automation: no warning")
	sess_feat.session_set_controller(sess, "flow.lua:commit", true)
	app_automation_note_input(app, sess)
	testing.expect(t, !automation_notice_active(app.automation_notice, sess), "a handoff passes input through: no warning")
	sess_feat.session_set_controller(sess, "flow.lua:commit", false)
	app_automation_note_input(app, sess)
	testing.expect(t, automation_notice_active(app.automation_notice, sess), "held input warns")
	other := new(sess_feat.Terminal_Session)
	defer free(other)
	testing.expect(t, !automation_notice_active(app.automation_notice, other), "only on that pane")
}

@(test)
test_takeover_dialog_is_modal_with_two_buttons :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	d := &app.takeover
	modal_anim_open(&d.anim)
	_ = modal_anim_update(&d.anim, 1.0)
	d.owner_len = copy(d.owner_buf[:], "flow.lua:commit")

	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = proc(_: rawptr, s: string, sz: f32) -> [2]f32 { return {f32(len(s)) * 7, sz * 1.2} }
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	gui.frame_begin(&u, 1280, 800, 0)
	_, shown := gui_takeover_dialog_build(&u, d)
	gui.frame_end(&u)
	testing.expect(t, shown, "takeover dialog shown")
	testing.expect(t, gui.modal_active(&u), "takeover dialog is modal")
	testing.expect(t, gui.pointer_over_ui(&u, {1, 1}), "modal scrim swallows clicks outside panel")

	cancel_x, take_x: f32 = -1, -1
	for c in gui.commands(&u) {
		if c.kind != .Text do continue
		if c.text == "Cancel" do cancel_x = c.rect.x
		if c.text == "Take over" do take_x = c.rect.x
	}
	testing.expect(t, cancel_x >= 0 && take_x > cancel_x, "Cancel left of Take over")
	testing.expect(t, takeover_dialog_handle_key(app, sdl3.K_A), "modal: other keys are swallowed")
	testing.expect(t, takeover_dialog_handle_key(app, sdl3.K_ESCAPE) && !d.anim.visible, "esc cancels")
	testing.expect(t, !takeover_dialog_handle_key(app, sdl3.K_RETURN), "closed: keys go to the pane again")
}

@(test)
test_takeover_without_an_automation_says_so :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer {
		delete(app.mux.panes)
		free(app)
	}
	sess := new(sess_feat.Terminal_Session)
	defer free(sess)
	append(&app.mux.panes, mux_feat.Pane_Entry{id = 1, session = sess, rect = {0, 0, 1200, 800}, is_focused = true})
	app.mux.focused_pane_id = 1
	app_takeover_open(app)
	testing.expect(t, !app.takeover.anim.visible, "nothing to take back: no dialog")
	testing.expect(t, automation_notice_active(app.automation_notice, sess) && app.automation_notice.kind == .None, "the focused pane says so")
	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = proc(_: rawptr, s: string, sz: f32) -> [2]f32 { return {f32(len(s)) * 7, sz * 1.2} }
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)
	text_buf: [192]u8
	gui.frame_begin(&u, 1280, 800, 0)
	vis3 := false
	if bp3, ok3 := automation_banner_props(&app.mux.panes[0], app.automation_notice.kind, 2.0, &text_buf); ok3 {
		_, vis3 = gui_widgets.banner(&u, bp3)
	}
	gui.frame_end(&u)
	testing.expect(t, vis3 && len(gui.commands(&u)) > 0, "the pill shows on a pane no automation drives")

	sess_feat.session_set_controller(sess, "flow.lua:commit", false)
	app_takeover_open(app)
	testing.expect(t, app.takeover.anim.visible && string(app.takeover.owner_buf[:app.takeover.owner_len]) == "flow.lua:commit", "the focused, held pane opens the dialog")
}

@(test)
test_takeover_finds_the_held_pane_of_the_active_tab :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer {
		delete(app.mux.panes)
		delete(app.tabs_mgr.entries)
		free(app)
	}
	typing, held, elsewhere := new(sess_feat.Terminal_Session), new(sess_feat.Terminal_Session), new(sess_feat.Terminal_Session)
	defer { free(typing); free(held); free(elsewhere) }
	sess_feat.session_set_controller(held, "a.lua:here", false)
	sess_feat.session_set_controller(elsewhere, "b.lua:other_tab", false)
	append(&app.mux.panes, mux_feat.Pane_Entry{id = 1, session = typing, is_focused = true})
	append(&app.mux.panes, mux_feat.Pane_Entry{id = 3, session = elsewhere})
	append(&app.mux.panes, mux_feat.Pane_Entry{id = 2, session = held})
	app.mux.focused_pane_id = 1
	append(&app.tabs_mgr.entries, tabs_feat.Tab_Entry{id = 1, active_pane_id = 2}, tabs_feat.Tab_Entry{id = 2, active_pane_id = 3})
	app.tabs_mgr.active_idx = 0
	app_takeover_open(app)
	testing.expect(t, app.takeover.anim.visible, "the dialog opens for the held pane of this tab")
	testing.expect_value(t, string(app.takeover.owner_buf[:app.takeover.owner_len]), "a.lua:here")
}

@(test)
test_modal_anim_spring_physics :: proc(t: ^testing.T) {
	a: Modal_Anim
	modal_anim_open(&a)
	// Advance open at 60 Hz until settled.
	steps := 0
	for modal_anim_update(&a, 1.0 / 60.0) && steps < 60 {
		steps += 1
	}
	testing.expect(t, steps > 3 && steps < 40, "open spring takes multiple frames and settles quickly")
	testing.expect_value(t, a.t, f32(1.0))
	testing.expect_value(t, a.vel, f32(0.0))
	testing.expect(t, !modal_anim_active(a), "settled open is not active")

	// Critically damped close: monotonic, zero overshoot below 0, decelerates to rest.
	modal_anim_close(&a)
	prev := a.t
	close_steps := 0
	for modal_anim_update(&a, 1.0 / 60.0) && close_steps < 60 {
		testing.expect(t, a.t <= prev && a.t >= 0, "close spring is monotonic and never overshoots below 0")
		prev = a.t
		close_steps += 1
	}
	testing.expect(t, close_steps > 3 && close_steps < 40, "close spring takes multiple frames and settles")
	testing.expect_value(t, a.t, f32(0.0))
	testing.expect(t, !a.closing && !modal_anim_shown(a), "close finishes cleanly")

	// Interrupt mid-close: reopening preserves position and velocity (C1 continuity).
	modal_anim_open(&a)
	_ = modal_anim_update(&a, 1.0)
	modal_anim_close(&a)
	_ = modal_anim_update(&a, 0.04)
	mid_t := a.t
	mid_v := a.vel
	testing.expect(t, mid_t > 0.1 && mid_t < 0.95 && mid_v < 0, "mid-close has non-zero position and negative velocity")
	modal_anim_open(&a)
	testing.expect_value(t, a.t, mid_t)
	testing.expect_value(t, a.vel, mid_v)
}

@(test)
test_quit_dialog_keeps_rows_and_kind_frozen_during_close_fade :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	app.quit.kind = .Kill_Session
	app.quit.count = 1
	app.quit.candidates[0].id = 42
	app.quit.phase = .Asking
	quit_dialog_open(&app.quit.dialog)
	_ = quit_dialog_update(&app.quit.dialog, 1.0)

	app_quit_cancel(app)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Idle)
	testing.expect(t, app.quit.dialog.anim.closing, "dialog is fading out")
	testing.expect_value(t, app.quit.count, 1)
	testing.expect_value(t, app.quit.kind, End_Kind.Kill_Session)
}
