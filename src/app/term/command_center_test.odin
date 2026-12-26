package term

import "core:testing"
import "vendor:sdl3"
import gui "../../../packages/gui"
import keymap "../../../packages/keymap"

@test
test_score_order :: proc(t: ^testing.T) {
	testing.expect_value(t, command_center_score("new", "new tab", ""), 1000)
	testing.expect_value(t, command_center_score("pane", "Split Pane Right", ""), 700)
	testing.expect_value(t, command_center_score("term", "Find in Terminal", ""), 700)
	testing.expect_value(t, command_center_score("lose", "Close Tab", ""), 400)
	testing.expect_value(t, command_center_score("desc", "Copy Text", "some description"), 150)
	testing.expect_value(t, command_center_score("spd", "Split Pane Down", ""), 50)
	testing.expect_value(t, command_center_score("zzz", "Copy Text", ""), 0)
}

@test
test_commands_grouped_with_headers :: proc(t: ^testing.T) {
	cc: Command_Center_State
	command_center_init(&cc)
	command_center_open(&cc)

	testing.expect_value(t, cc.rows[0].kind, Command_Center_Row_Kind.Header)
	testing.expect_value(t, cc.rows[0].category, Action_Category.Sessions)

	for i in 1..<cc.row_count {
		if cc.rows[i].kind == .Header {
			testing.expect(t, cc.rows[i-1].kind != .Header, "no consecutive headers")
		}
	}
	for i in 0..<cc.row_count {
		if cc.rows[i].kind == .Action {
			testing.expect(t, cc.rows[i].action != .Command_Center_Toggle, "toggle absent")
		}
	}
	testing.expect(t, cc.rows[cc.selected_idx].kind != .Header, "selected not header")
}

@test
test_commands_query_sorted :: proc(t: ^testing.T) {
	cc: Command_Center_State
	command_center_init(&cc)
	defer command_center_destroy(&cc)
	command_center_open(&cc)
	command_center_handle_text(&cc, "pane")

	for i in 0..<cc.row_count {
		testing.expect(t, cc.rows[i].kind != .Header, "no headers")
	}
	for i in 1..<cc.row_count {
		testing.expect(t, cc.rows[i-1].score >= cc.rows[i].score, "non-increasing")
	}
}

@test
test_navigation_skips_headers_and_wraps :: proc(t: ^testing.T) {
	cc: Command_Center_State
	command_center_init(&cc)
	command_center_open(&cc)

	for _ in 0..<(cc.row_count + 5) {
		testing.expect(t, cc.rows[cc.selected_idx].kind != .Header, "not header")
		command_center_handle_key(&cc, sdl3.K_DOWN, sdl3.KMOD_NONE)
	}

	// move to first selectable
	for i in 0..<cc.row_count {
		if cc.rows[i].kind != .Header {
			cc.selected_idx = i
			break
		}
	}
	command_center_handle_key(&cc, sdl3.K_UP, sdl3.KMOD_NONE)

	last_sel := 0
	for i := cc.row_count - 1; i >= 0; i -= 1 {
		if cc.rows[i].kind != .Header {
			last_sel = i
			break
		}
	}
	testing.expect_value(t, cc.selected_idx, last_sel)
}

// The palette finds commands only: Tab changes nothing, and Enter runs the selected one.
@test
test_tab_key_is_kept_and_enter_runs_the_command :: proc(t: ^testing.T) {
	cc: Command_Center_State
	command_center_init(&cc)
	defer command_center_destroy(&cc)
	command_center_open(&cc)
	command_center_handle_text(&cc, "new tab")
	rows, selected := cc.row_count, cc.selected_idx

	res := command_center_handle_key(&cc, sdl3.K_TAB, sdl3.KMOD_NONE)
	testing.expect(t, res.handled && res.outcome == .None, "the palette keeps Tab")
	testing.expect_value(t, string(cc.query_buf[:]), "new tab")
	testing.expect(t, cc.row_count == rows && cc.selected_idx == selected, "Tab changes nothing")

	res = command_center_handle_key(&cc, sdl3.K_RETURN, sdl3.KMOD_NONE)
	testing.expect_value(t, res.outcome, Command_Center_Outcome.Run_Action)
	testing.expect_value(t, res.action, Action_Id.Tab_New)
	testing.expect(t, !cc.visible, "closed")
}

@test
test_enter_without_a_match_keeps_the_palette_open :: proc(t: ^testing.T) {
	cc: Command_Center_State
	command_center_init(&cc)
	defer command_center_destroy(&cc)
	command_center_open(&cc)
	command_center_handle_text(&cc, "zzzz")
	testing.expect_value(t, cc.row_count, 0)

	res := command_center_handle_key(&cc, sdl3.K_RETURN, sdl3.KMOD_NONE)
	testing.expect(t, res.handled && res.outcome == .None, "nothing to run")
	testing.expect(t, cc.visible, "still open")
}

@test
test_command_center_animation :: proc(t: ^testing.T) {
	cc: Command_Center_State
	command_center_init(&cc)
	command_center_open(&cc)
	testing.expect_value(t, cc.anim_t, f32(0))

	anim := command_center_update(&cc, 0.06)
	testing.expect(t, anim, "animating")
	testing.expect(t, cc.anim_t > 0 && cc.anim_t < 1, "range")

	anim2 := command_center_update(&cc, 1.0)
	testing.expect_value(t, cc.anim_t, f32(1))
	testing.expect(t, !anim2, "not animating")

	command_center_close(&cc)
	testing.expect(t, !cc.visible, "visible false")
	testing.expect(t, cc.closing, "closing true")

	anim3 := command_center_update(&cc, 1.0)
	testing.expect(t, !cc.closing, "closing false")
	testing.expect_value(t, cc.anim_t, f32(0))
	testing.expect(t, !anim3, "not animating")
}

@test
test_command_center_emit_uses_tokens_and_hit_rects :: proc(t: ^testing.T) {
	km: keymap.Keymap
	_, km_ok := term_gui_keymap_init(&km, .Mac)
	testing.expect(t, km_ok, "gui keymap init")
	defer keymap.keymap_destroy(&km)

	measure :: proc(_: rawptr, s: string, sz: f32) -> [2]f32 { return {f32(len(s)) * 7, sz * 1.2} }
	carets := gui.Text_Carets_Measure{measure = measure}
	cfg := gui.DEFAULT_CONFIG
	cfg.keymap = &km
	cfg.measure_text = measure
	cfg.text_carets, cfg.text_carets_user = gui.text_carets_from_measure(&carets)

	u: gui.Ui
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	cc: Command_Center_State
	command_center_init(&cc)
	defer command_center_destroy(&cc)
	command_center_open(&cc)
	_ = command_center_update(&cc, 1.0)

	gui.frame_begin(&u, 1280, 800, 0)
	_, shown := gui_command_center_build(&u, &cc, &km)
	gui.frame_end(&u)

	testing.expect(t, shown, "palette shown")
	testing.expect(t, gui.modal_active(&u), "palette is modal")
	testing.expect(t, len(gui.commands(&u)) > 0, "palette emits gui commands")
}
