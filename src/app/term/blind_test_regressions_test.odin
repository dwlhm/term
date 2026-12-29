package term

// Focused regression tests for findings from the GUI blind test (B2..B14, M1, M6, UX & Settings).

import "core:strings"
import "core:testing"
import "core:time"
import "vendor:sdl3"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import keymap "../../../packages/keymap"
import core_terminal "../../../packages/vt"
import core_term_render "../../core/render/terminal"
import sess_feat "../../features/session"
import proto "../../../packages/session_wire"

// B2 & B4: Font zoom shifted/keypad bindings and uppercase ASCII normalization.
@(test)
test_blind_b2_b4_zoom_and_uppercase_cmd_a :: proc(t: ^testing.T) {
	km: keymap.Keymap
	_, ok := term_keymap_init(&km, .Mac)
	testing.expect(t, ok, "Mac keymap must build")
	defer keymap.keymap_destroy(&km)

	path_buf: [3]keymap.Scope
	path := term_focus_path(false, &path_buf)
	resolve :: proc(km: ^keymap.Keymap, path: []keymap.Scope, k: sdl3.Keycode, m: sdl3.Keymod) -> Action_Id {
		r: keymap.Resolver
		res := keymap.resolve(km, &r, path, key_event_from_sdl({key = k, mod = m, down = true}))
		if res.kind != .Command do return .None
		act, _ := command_to_action(res.command)
		return act
	}

	testing.expect_value(t, resolve(&km, path, sdl3.K_EQUALS, sdl3.KMOD_GUI), Action_Id.Font_Zoom_In)
	testing.expect_value(t, resolve(&km, path, sdl3.K_PLUS, sdl3.KMOD_GUI | sdl3.KMOD_SHIFT), Action_Id.Font_Zoom_In)
	testing.expect_value(t, resolve(&km, path, sdl3.K_KP_PLUS, sdl3.KMOD_GUI), Action_Id.Font_Zoom_In)
	testing.expect_value(t, resolve(&km, path, sdl3.K_KP_MINUS, sdl3.KMOD_GUI), Action_Id.Font_Zoom_Out)
	testing.expect_value(t, resolve(&km, path, sdl3.K_KP_0, sdl3.KMOD_GUI), Action_Id.Font_Zoom_Reset)
	// B4: uppercase 'A' (0x41) normalizes to lowercase K_A so ⌘A always resolves.
	testing.expect_value(t, resolve(&km, path, sdl3.Keycode('A'), sdl3.KMOD_GUI), Action_Id.Select_All)
}

// B3: Search bar displays match count "N/M" and supports Cmd+A select-all + overwrite.
@(test)
test_blind_b3_search_bar_count_and_cmd_a :: proc(t: ^testing.T) {
	u: gui.Ui
	km: keymap.Keymap
	_, km_ok := term_gui_keymap_init(&km, .Mac)
	testing.expect(t, km_ok, "gui keymap builds")
	defer keymap.keymap_destroy(&km)

	measure :: proc(_: rawptr, text: string, size: f32) -> [2]f32 {
		n := 0
		for _ in text do n += 1
		return {f32(n) * 7, size * 1.2}
	}
	carets := gui.Text_Carets_Measure{measure = measure}
	cfg := gui.DEFAULT_CONFIG
	cfg.keymap = &km
	cfg.measure_text = measure
	cfg.text_carets, cfg.text_carets_user = gui.text_carets_from_measure(&carets)
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	s: Search_State
	defer delete(s.query_buf)
	s.active = true
	s.focus_requested = true
	append(&s.query_buf, "needle")
	s.has_match = true
	s.match_index = 4
	s.match_count = 5

	now := time.Duration(0)
	step := proc(u: ^gui.Ui, s: ^Search_State, now: ^time.Duration) -> Search_Bar_Result {
		now^ += 16 * time.Millisecond
		gui.frame_begin(u, 1000, 600, now^)
		res, _ := gui_search_bar_build(u, s, 40, .Top_Right, 0)
		gui.frame_end(u)
		return res
	}
	_ = step(&u, &s, &now)
	_ = step(&u, &s, &now)

	found_ratio := false
	for c in gui.commands(&u) do if c.kind == .Text && c.text == "4/5" do found_ratio = true
	testing.expect(t, found_ratio, "search bar displays 4/5 match counter")

	// Cmd+A selects entire query; typing 'x' replaces it instead of appending to "needle".
	gui.input_key(&u, keymap.K_A, true, {.Super})
	gui.input_key(&u, keymap.K_A, false, {.Super})
	_ = step(&u, &s, &now)
	gui.input_text(&u, "x")
	_ = step(&u, &s, &now)
	testing.expect_value(t, string(s.query_buf[:]), "x")
}

// B10: Take Back Control dialog body is a complete sentence (not truncated at "drives it.").
@(test)
test_blind_b10_takeover_body_complete :: proc(t: ^testing.T) {
	d: Takeover_Dialog_State
	modal_anim_open(&d.anim)
	_ = modal_anim_update(&d.anim, 1.0)
	d.owner_len = copy(d.owner_buf[:], "agent.lua:job")

	btns: [len(Takeover_Button)]gui_widgets.Dialog_Button
	hints: [2]gui_widgets.Dialog_Hint
	props, ok := takeover_dialog_props(&d, &btns, &hints)
	testing.expect(t, ok)
	testing.expect(t, !strings.has_prefix(props.body_text, "drives it"), "body must not start mid-sentence")
	testing.expect(t, len(props.body_text) > 20, "body must be a full explanatory sentence")
	testing.expect_value(t, props.highlight_text, "agent.lua:job")
}

// B12: Plain-text URL detection trims trailing punctuation and rejects unsupported schemes.
@(test)
test_blind_b12_plain_url_span :: proc(t: ^testing.T) {
	sess := sess_feat.session_create({cols = 80, rows = 4}, 0, {})
	defer sess_feat.session_destroy(sess)
	core_terminal.terminal_feed_string(&sess.term, "see (https://example.com/a?b=1). or mailto:hi@test.io,")

	buf: [512]u8
	s1, e1, u1, ok1 := _plain_url_span(&sess.term, 0, 12, buf[:])
	testing.expect(t, ok1, "plain https URL detected")
	testing.expect_value(t, s1, 5)
	testing.expect_value(t, e1, 29)
	testing.expect_value(t, u1, "https://example.com/a?b=1")

	_, _, u2, ok2 := _plain_url_span(&sess.term, 0, 42, buf[:])
	testing.expect(t, ok2, "plain mailto URL detected")
	testing.expect_value(t, u2, "mailto:hi@test.io")

	_, _, _, ok3 := _plain_url_span(&sess.term, 0, 1, buf[:])
	testing.expect(t, !ok3, "ordinary word is not a URL")
}

// B14: IME composition swallows keys and arms Return guard immediately after commit.
@(test)
test_blind_b14_ime_composition_and_commit_guard :: proc(t: ^testing.T) {
	ime: Ime_State

	// While composing, Return/Escape/letters are swallowed by the IME.
	ime_on_editing(&ime, "にほん", 0, 3)
	testing.expect(t, ime.active, "IME active during composition")
	testing.expect_value(t, ime_text(&ime), "にほん")
	testing.expect(t, ime_should_consume_key(&ime, {key = sdl3.K_RETURN, timestamp = 1000}), "Return swallowed during composition")
	testing.expect(t, ime_should_consume_key(&ime, {key = sdl3.K_ESCAPE, timestamp = 1000}), "Escape swallowed during composition")

	// Commit clears preedit and guards against stray commit Return on the same burst.
	ime_on_commit(&ime, 2000)
	testing.expect(t, !ime.active, "preedit cleared after commit")
	testing.expect(t, ime_should_consume_key(&ime, {key = sdl3.K_RETURN, timestamp = 2000}), "commit Return swallowed")
	// Once consumed, subsequent Return reaches the shell again.
	testing.expect(t, !ime_should_consume_key(&ime, {key = sdl3.K_RETURN, timestamp = 3000}), "subsequent Return passes through")
}

// M1: Upward selection (start_row > end_row) highlights rows between end and start.
@(test)
test_blind_m1_upward_selection_normalized :: proc(t: ^testing.T) {
	testing.expect(t, core_term_render._terminal_renderer_is_cell_selected(2, 4, true, 5, 10, 2, 4), "top-left endpoint selected")
	testing.expect(t, core_term_render._terminal_renderer_is_cell_selected(3, 0, true, 5, 10, 2, 4), "middle row selected")
	testing.expect(t, core_term_render._terminal_renderer_is_cell_selected(5, 10, true, 5, 10, 2, 4), "bottom-right endpoint selected")
	testing.expect(t, !core_term_render._terminal_renderer_is_cell_selected(2, 3, true, 5, 10, 2, 4), "before start not selected")
	testing.expect(t, !core_term_render._terminal_renderer_is_cell_selected(5, 11, true, 5, 10, 2, 4), "after end not selected")
}

// B8: Peek launched from Top Bar popover (not Overview) stays open when Overview is closed.
@(test)
test_blind_b8_peek_from_top_bar_stays_open :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	app.peek.active = true
	app.peek.opened_from_overview = false
	app.peek.session_id = 42
	// Overview is closed, yet app_peek_sync must NOT auto-close a top-bar Peek.
	testing.expect(t, !overview_is_open(&app.overview))
	app_peek_sync(app)
	testing.expect(t, app.peek.active, "top-bar Peek must remain open without Overview")
}

// B9: Sessions attached to another live window are excluded from Background Sessions.
@(test)
test_blind_b9_attached_session_not_in_background :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer {
		sess_feat.session_registry_destroy(&app.session_reg)
		free(app)
	}
	sess_feat.session_registry_init(&app.session_reg)
	// Row with attached = true (belongs to another window) must not appear in session_reg.
	_ = _apply_row(app, proto.Session_Row{id = 77, state = .Running, attached = true, title = "other-win"}, "")
	testing.expect_value(t, sess_feat.session_registry_count(&app.session_reg), 0)
	// Detached row DOES appear in session_reg.
	_ = _apply_row(app, proto.Session_Row{id = 78, state = .Running, attached = false, title = "bg-job"}, "")
	testing.expect_value(t, sess_feat.session_registry_count(&app.session_reg), 1)
}

// Settings: Plain-English descriptions (no raw config keys) + Font cycle/reset.
@(test)
test_blind_settings_plain_english_and_font_choice :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	app.settings.open = true
	app.settings.anim.t = 1

	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = proc(_: rawptr, text: string, size: f32) -> [2]f32 { return {f32(len(text)) * 7, size * 1.2} }
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	// Check every section has zero raw dot-key strings exposed.
	for sec in 0 ..< 4 {
		app.settings.active_section = sec
		gui.frame_begin(&u, 1000, 700, 0)
		_, shown := gui_settings_build(&u, &app.settings, &app.config, nil)
		gui.frame_end(&u)
		testing.expect(t, shown)
		for c in gui.commands(&u) {
			if c.kind != .Text do continue
			testing.expectf(t, c.text != "theme.mode" && c.text != "padding.x" && c.text != "drop.animation" && c.text != "kitty_super_keys",
				"raw config key %q leaked into Settings UI", c.text)
		}
	}

	// Cycling Font_Family updates cfg.font.family and Reset restores system default.
	settings_apply_result(app, {row_id = u64(Settings_Row_Id.Font_Family), choice_cycled = true}, persist = false)
	testing.expect(t, len(app.config.font.family) > 0, "Font choice cycles to named font")
	settings_apply_result(app, {row_id = u64(Settings_Row_Id.Font_Family), reset_clicked = true}, persist = false)
	testing.expect_value(t, app.config.font.family, "")
}
