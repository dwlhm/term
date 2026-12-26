package term

import "core:testing"
import "vendor:sdl3"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import keymap "../../../packages/keymap"

@test
test_command_center_input_navigation_and_deletion :: proc(t: ^testing.T) {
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

	step := proc(u: ^gui.Ui, cc: ^Command_Center_State) {
		gui.frame_begin(u, 1200, 800, 0)
		res, _ := gui_command_center_build(u, cc)
		gui.frame_end(u)
		_ = command_center_apply_palette_result(cc, res)
	}

	step(&u, &cc)
	gui.input_text(&u, "git status")
	step(&u, &cc)
	testing.expect_value(t, string(cc.query_buf[:]), "git status")

	// Option + Backspace deletes "status"
	gui.input_key(&u, keymap.K_BACKSPACE, true, {.Alt})
	gui.input_key(&u, keymap.K_BACKSPACE, false, {.Alt})
	step(&u, &cc)
	testing.expect_value(t, string(cc.query_buf[:]), "git ")

	// Cmd + Backspace deletes "git " to beginning
	gui.input_key(&u, keymap.K_BACKSPACE, true, {.Super})
	gui.input_key(&u, keymap.K_BACKSPACE, false, {.Super})
	step(&u, &cc)
	testing.expect_value(t, string(cc.query_buf[:]), "")

	// Selection and replace
	gui.input_text(&u, "tab")
	step(&u, &cc)
	testing.expect_value(t, string(cc.query_buf[:]), "tab")

	gui.input_key(&u, keymap.K_A, true, {.Super})
	gui.input_key(&u, keymap.K_A, false, {.Super})
	step(&u, &cc)
	gui.input_text(&u, "help")
	step(&u, &cc)
	testing.expect_value(t, string(cc.query_buf[:]), "help")
}

@test
test_search_input_navigation_and_deletion :: proc(t: ^testing.T) {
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

	search: Search_State
	defer search_destroy(&search)
	search.active = true
	search.focus_requested = true

	step := proc(u: ^gui.Ui, s: ^Search_State) -> Search_Bar_Result {
		gui.frame_begin(u, 1200, 800, 0)
		res, _ := gui_search_bar_build(u, s, 44)
		gui.frame_end(u)
		return res
	}

	_ = step(&u, &search) // opens and focuses text_field
	gui.input_text(&u, "find me")
	res := step(&u, &search)
	testing.expect(t, res.changed, "typing reports changed")
	testing.expect_value(t, string(search.query_buf[:]), "find me")

	// Option + Backspace deletes word "me"
	gui.input_key(&u, keymap.K_BACKSPACE, true, {.Alt})
	gui.input_key(&u, keymap.K_BACKSPACE, false, {.Alt})
	res = step(&u, &search)
	testing.expect(t, res.changed, "alt+backspace reports changed")
	testing.expect_value(t, string(search.query_buf[:]), "find ")

	// Cmd + Backspace deletes to start
	gui.input_key(&u, keymap.K_BACKSPACE, true, {.Super})
	gui.input_key(&u, keymap.K_BACKSPACE, false, {.Super})
	res = step(&u, &search)
	testing.expect(t, res.changed, "cmd+backspace reports changed")
	testing.expect_value(t, string(search.query_buf[:]), "")

	// Selection via Cmd + A and backspace
	gui.input_text(&u, "needle")
	_ = step(&u, &search)
	gui.input_key(&u, keymap.K_A, true, {.Super})
	gui.input_key(&u, keymap.K_A, false, {.Super})
	_ = step(&u, &search)
	gui.input_key(&u, keymap.K_BACKSPACE, true, {})
	gui.input_key(&u, keymap.K_BACKSPACE, false, {})
	_ = step(&u, &search)
	testing.expect_value(t, string(search.query_buf[:]), "")

	// Enter and Escape
	gui.input_key(&u, keymap.K_ENTER, true, {})
	gui.input_key(&u, keymap.K_ENTER, false, {})
	res = step(&u, &search)
	testing.expect(t, res.submit_next, "enter submits next")

	gui.input_key(&u, keymap.K_ENTER, true, {.Shift})
	gui.input_key(&u, keymap.K_ENTER, false, {.Shift})
	res = step(&u, &search)
	testing.expect(t, res.submit_prev, "shift+enter submits prev")

	gui.input_key(&u, keymap.K_ESCAPE, true, {})
	gui.input_key(&u, keymap.K_ESCAPE, false, {})
	res = step(&u, &search)
	testing.expect(t, res.close, "esc closes search")
	_ = gui_widgets.Text_Field_Options{}
}
