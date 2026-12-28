package gui_tests

import "core:mem"
import "core:testing"
import gui ".."
import w "../widgets"
import keymap "../../keymap"

@(private = "file")
_settings_ui :: proc(t: ^testing.T, u: ^gui.Ui) {
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = proc(_: rawptr, text: string, size: f32) -> [2]f32 { return {f32(len(text)) * 7, size * 1.2} }
	testing.expect_value(t, gui.init(u, cfg), nil)
}

@(private = "file")
_settings_draw :: proc(u: ^gui.Ui, props: w.Settings_Props) -> w.Settings_Result {
	gui.frame_begin(u, 1000, 700, 0)
	res := w.settings_modal(u, props)
	gui.frame_end(u)
	return res
}

@(private = "file")
_find_text :: proc(u: ^gui.Ui, s: string) -> (gui.Cmd, bool) {
	for c in gui.commands(u) do if c.kind == .Text && c.text == s do return c, true
	return {}, false
}

@(private = "file")
_click_at :: proc(u: ^gui.Ui, props: w.Settings_Props, x, y: f32) -> w.Settings_Result {
	gui.input_mouse_move(u, x, y)
	_ = _settings_draw(u, props)
	gui.input_mouse_button(u, true)
	_ = _settings_draw(u, props)
	gui.input_mouse_button(u, false)
	return _settings_draw(u, props)
}

@(test)
settings_modal_switches_sections_and_triggers_controls :: proc(t: ^testing.T) {
	u: gui.Ui
	_settings_ui(t, &u)
	defer gui.destroy(&u)

	sections := [?]w.Settings_Section{{id = 1, title = "Appearance"}, {id = 2, title = "Terminal"}}
	rows := [?]w.Settings_Row {
		{id = 10, section = 0, label = "Text Size", key_label = "font.size", value_text = "15 pt", kind = .Stepper, changed = true, reset_label = "Reset to 13"},
		{id = 11, section = 0, label = "Blur", key_label = "window.blur", kind = .Toggle, on = true},
		{id = 12, section = 0, label = "Corner", key_label = "status_corner.default", value_text = "Top Right", kind = .Choice},
		{id = 20, section = 1, label = "Shell Integration", key_label = "shell_integration", kind = .Toggle, on = true},
	}
	props := w.Settings_Props{
		title          = "Settings",
		subtitle       = "Saves immediately",
		close_label    = "Close Settings",
		sections       = sections[:],
		active_section = 0,
		rows           = rows[:],
	}
	res := _settings_draw(&u, props)
	testing.expect(t, res.shown)
	_, has_size := _find_text(&u, "Text Size")
	_, has_key := _find_text(&u, "font.size")
	_, has_reset := _find_text(&u, "Reset to 13")
	_, has_other := _find_text(&u, "Shell Integration")
	testing.expect(t, has_size && has_key && has_reset && !has_other)

	// Click "Reset to 13".
	rc, _ := _find_text(&u, "Reset to 13")
	res = _click_at(&u, props, rc.rect.x + rc.rect.w / 2, rc.rect.y + rc.rect.h / 2)
	testing.expect(t, res.reset_clicked && res.row_id == 10)

	// Click "+" stepper button.
	plus, _ := _find_text(&u, "+")
	res = _click_at(&u, props, plus.rect.x + plus.rect.w / 2, plus.rect.y + plus.rect.h / 2)
	testing.expect(t, res.row_id == 10 && res.step_delta == 1)

	// Click Choice pill.
	ch, _ := _find_text(&u, "Top Right")
	res = _click_at(&u, props, ch.rect.x + ch.rect.w / 2, ch.rect.y + ch.rect.h / 2)
	testing.expect(t, res.choice_cycled && res.row_id == 12)

	// Click "Terminal" section in sidebar.
	sec, _ := _find_text(&u, "Terminal")
	res = _click_at(&u, props, sec.rect.x + sec.rect.w / 2, sec.rect.y + sec.rect.h / 2)
	testing.expect(t, res.section_changed && res.section_index == 1)

	// Close pill floats outside the card, above its top edge.
	cl, _ := _find_text(&u, "Close Settings")
	card := gui.Cmd{}
	for c in gui.commands(&u) do if c.kind == .Rect && c.radius == 14 { card = c; break }
	testing.expect(t, cl.rect.y + cl.rect.h <= card.rect.y, "Close Settings pill sits above the card")
	res = _click_at(&u, props, cl.rect.x + cl.rect.w / 2, cl.rect.y + cl.rect.h / 2)
	testing.expect(t, res.close)
}

@(test)
settings_modal_escape_closes_after_clicking_menu_rows :: proc(t: ^testing.T) {
	u: gui.Ui
	_settings_ui(t, &u)
	defer gui.destroy(&u)

	sections := [?]w.Settings_Section{{id = 1, title = "Appearance"}, {id = 2, title = "Terminal"}}
	rows := [?]w.Settings_Row {
		{id = 10, section = 0, label = "Blur", key_label = "window.blur", kind = .Toggle, on = true},
		{id = 20, section = 1, label = "Shell Integration", key_label = "shell_integration", kind = .Toggle, on = true},
	}
	props := w.Settings_Props{
		title          = "Settings",
		close_label    = "Close Settings",
		sections       = sections[:],
		active_section = 0,
		rows           = rows[:],
	}

	// Open and press Escape immediately -> closes.
	_ = _settings_draw(&u, props)
	_ = _settings_draw(&u, props)
	gui.input_key(&u, keymap.K_ESCAPE, true, {}, false)
	testing.expect(t, _settings_draw(&u, props).close, "Escape closes on open")

	// Click a sidebar section, switch to it, click a row inside the list, then press Escape.
	sec, _ := _find_text(&u, "Terminal")
	res := _click_at(&u, props, sec.rect.x + sec.rect.w / 2, sec.rect.y + sec.rect.h / 2)
	testing.expect(t, res.section_changed && res.section_index == 1)
	props.active_section = 1
	_ = _settings_draw(&u, props)
	row_lbl, _ := _find_text(&u, "Shell Integration")
	_ = _click_at(&u, props, row_lbl.rect.x + 10, row_lbl.rect.y + 5)
	_ = _settings_draw(&u, props)
	gui.input_key(&u, keymap.K_ESCAPE, true, {}, false)
	testing.expect(t, _settings_draw(&u, props).close, "Escape closes after clicking inside settings list")
}

@(test)
settings_modal_does_not_allocate_in_steady_state :: proc(t: ^testing.T) {
	u: gui.Ui
	_settings_ui(t, &u)
	defer gui.destroy(&u)

	sections := [?]w.Settings_Section{{id = 1, title = "Appearance"}}
	rows := [?]w.Settings_Row {
		{id = 10, section = 0, label = "Text Size", key_label = "font.size", value_text = "13 pt", kind = .Stepper},
		{id = 11, section = 0, label = "Blur", key_label = "window.blur", kind = .Toggle, on = true},
	}
	props := w.Settings_Props{title = "Settings", sections = sections[:], rows = rows[:]}
	for _ in 0 ..< 3 do _ = _settings_draw(&u, props)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)
	for _ in 0 ..< 30 do _ = _settings_draw(&u, props)
	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
settings_modal_renders_row_icon_and_action_button :: proc(t: ^testing.T) {
	u: gui.Ui
	_settings_ui(t, &u)
	defer gui.destroy(&u)

	sections := [?]w.Settings_Section{{id = 1, title = "Icons"}}
	ref := gui.Image_Ref{key = 42, version = 1, uv = {0, 0, 1, 1}}
	rows := [?]w.Settings_Row {
		{id = 99, section = 0, icon = ref, label = "nvim", key_label = "program_icons.nvim", kind = .Action, action_label = "Choose…", changed = true, reset_label = "Reset"},
	}
	props := w.Settings_Props{title = "Settings", sections = sections[:], rows = rows[:]}
	_ = _settings_draw(&u, props)

	found_img := false
	for c in gui.commands(&u) {
		if c.kind == .Image && c.image == ref && c.radius > 0 {
			found_img = true
			break
		}
	}
	testing.expect(t, found_img, "settings row draws leading circular icon")

	btn, ok := _find_text(&u, "Choose…")
	testing.expect(t, ok, "action button visible")
	res := _click_at(&u, props, btn.rect.x + btn.rect.w / 2, btn.rect.y + btn.rect.h / 2)
	testing.expect(t, res.action_clicked && res.row_id == 99, "action button click reported")
}
