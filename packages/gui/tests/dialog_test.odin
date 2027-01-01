package gui_tests

// Dialog: confirm and list layout, button clicks, Enter/Esc/Tab, scrim clicks,
// scrolling, opacity fade, and zero steady-state allocations.

import "core:mem"
import "core:testing"
import gui ".."
import w "../widgets"
import keymap "../../keymap"

@(private = "file")
WIN :: [2]f32{800, 600}

@(private = "file")
Harness :: struct {
	ui:     gui.Ui,
	props:  w.Dialog_Props,
	buttons: [2]w.Dialog_Button,
	rows:   [24]w.Dialog_Row,
	hints:  [2]w.Dialog_Hint,
	res:    w.Dialog_Result,
}

@(private = "file")
measure :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	runes := 0
	for _ in text do runes += 1
	return {f32(runes) * 7, size * 1.2}
}

@(private = "file")
alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	clamped := clamp(a, 0, 1)
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(clamp(base * clamped, 0, 1) * 255))
}

@(private = "file")
harness_init :: proc(t: ^testing.T, h: ^Harness) {
	measure_carets := gui.Text_Carets_Measure{measure = measure}
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = measure
	cfg.text_carets, cfg.text_carets_user = gui.text_carets_from_measure(&measure_carets)
	testing.expect_value(t, gui.init(&h.ui, cfg), nil)
	gui.input_mouse_move(&h.ui, -1, -1)
}

@(private = "file")
harness_destroy :: proc(t: ^testing.T, h: ^Harness, loc := #caller_location) {
	for e in gui.errors_take(&h.ui) do testing.expectf(t, false, "gui error: %s", e, loc = loc)
	testing.expect(t, !gui.cmd_overflow(&h.ui), "commands dropped", loc = loc)
	gui.destroy(&h.ui)
}

@(private = "file")
frame :: proc(h: ^Harness) -> w.Dialog_Result {
	gui.frame_begin(&h.ui, WIN.x, WIN.y, 0)
	h.res = w.dialog(&h.ui, h.props)
	gui.frame_end(&h.ui)
	return h.res
}

@(private = "file")
settle :: proc(t: ^testing.T, h: ^Harness, loc := #caller_location) {
	for _ in 0 ..< 10 {
		frame(h)
		if !gui.wants_frame(&h.ui, 0) do return
	}
	testing.expect(t, false, "dialog never stops asking for frames", loc = loc)
}

@(private = "file")
key :: proc(h: ^Harness, k: keymap.Key) -> w.Dialog_Result {
	gui.input_key(&h.ui, k, true, {})
	gui.input_key(&h.ui, k, false, {})
	return frame(h)
}

@(private = "file")
click :: proc(h: ^Harness, p: [2]f32) -> w.Dialog_Result {
	gui.input_mouse_move(&h.ui, p.x, p.y)
	frame(h)
	gui.input_mouse_button(&h.ui, true)
	frame(h)
	gui.input_mouse_button(&h.ui, false)
	return frame(h)
}

@(private = "file")
center :: proc(r: gui.Layout_Rect) -> [2]f32 {return {r.x + r.w / 2, r.y + r.h / 2}}

@(private = "file")
text_rect :: proc(ui: ^gui.Ui, s: string) -> (gui.Layout_Rect, bool) {
	for c in gui.commands(ui) do if c.kind == .Text && c.text == s do return c.rect, true
	return {}, false
}

@(private = "file")
cmd_color :: proc(ui: ^gui.Ui, kind: gui.Cmd_Kind, color: gui.Color) -> (gui.Cmd, bool) {
	for c in gui.commands(ui) do if c.kind == kind && c.color == color do return c, true
	return {}, false
}

// card_rect is where the dialog's card was drawn, which every result tells.
@(private = "file")
card_rect :: proc(h: ^Harness) -> gui.Layout_Rect {
	card, _ := cmd_color(&h.ui, .Rect, alpha(w.DIALOG_THEME_DEFAULT.panel_bg, 1))
	return card.rect
}

@(private = "file")
confirm_props :: proc(h: ^Harness) {
	h.buttons = {
		{id = 10, label = "Cancel", keycap = "Esc", kind = .Secondary},
		{id = 11, label = "Confirm", keycap = "Enter", kind = .Primary},
	}
	h.hints = {
		{label = "Confirm", key = "Enter"},
		{label = "Close", key = "Esc"},
	}
	h.props = {
		title          = "Discard changes?",
		highlight_text = "draft.md",
		body_text      = "The edits will be lost.",
		buttons        = h.buttons[:2],
		hints          = h.hints[:2],
		opacity        = 1,
	}
}

@(private = "file")
list_props :: proc(h: ^Harness, count: int) {
	for i in 0 ..< count {
		h.rows[i] = {
			title    = "row-title",
			subtitle = "row-subtitle",
			badge    = "badge",
			badge_color = w.DIALOG_THEME_DEFAULT.highlight_text,
		}
	}
	h.buttons = {
		{id = 20, label = "Back", kind = .Secondary},
		{id = 21, label = "Open", kind = .Primary},
	}
	h.props = {
		title   = "Choose one",
		rows    = h.rows[:count],
		buttons = h.buttons[:2],
		opacity = 1,
	}
}

@(test)
dialog_confirm_layout :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	confirm_props(&h)
	settle(t, &h)
	theme := w.DIALOG_THEME_DEFAULT

	// Scrim fills the window and the panel is centred.
	scrim, ok := cmd_color(&h.ui, .Rect, alpha(theme.scrim_bg, 1))
	testing.expect(t, ok, "scrim drawn")
	testing.expect_value(t, scrim.rect, gui.Layout_Rect{0, 0, WIN.x, WIN.y})
	testing.expect(t, gui.modal_active(&h.ui), "backdrop is modal")

	panel, has_panel := cmd_color(&h.ui, .Rect, alpha(theme.panel_bg, 1))
	testing.expect(t, has_panel, "panel drawn")
	testing.expect(t, abs(center(panel.rect).x - WIN.x / 2) <= 1, "panel centred horizontally")
	testing.expect_value(t, panel.radius, theme.radius)
	testing.expect_value(t, panel.top_highlight, alpha(theme.panel_top_highlight, 1))
	testing.expect_value(t, panel.bottom_shade, alpha(theme.panel_bottom_shade, 1))
	shadow, has_shadow := cmd_color(&h.ui, .Shadow, alpha(theme.panel_shadow.color, 1))
	testing.expect(t, has_shadow && shadow.rect == panel.rect, "panel shadow")
	testing.expect_value(t, shadow.shadow, theme.panel_shadow)
	border, has_border := cmd_color(&h.ui, .Border, alpha(theme.panel_border, 1))
	testing.expect(t, has_border && border.rect == panel.rect, "panel border")

	// Text, highlight callout and keycaps are present.
	for s in ([?]string{"Discard changes?", "draft.md", "The edits will be lost.", "Cancel", "Confirm", "Enter", "Esc"}) {
		_, found := text_rect(&h.ui, s)
		testing.expectf(t, found, "%q is drawn", s)
	}
	hl, has_hl := cmd_color(&h.ui, .Rect, alpha(theme.highlight_bg, 1))
	testing.expect(t, has_hl && hl.rect.w == panel.rect.w - 32, "highlight callout")
	_, has_primary := cmd_color(&h.ui, .Rect, alpha(theme.btn_primary_bg, 1))
	testing.expect(t, has_primary, "primary button colour")
	_, has_keycap := cmd_color(&h.ui, .Rect, alpha(theme.keycap_bg, 1))
	testing.expect(t, has_keycap, "keycap background")
}

@(test)
dialog_list_layout_and_scroll :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	list_props(&h, 24)
	settle(t, &h)

	panel, ok := cmd_color(&h.ui, .Rect, alpha(w.DIALOG_THEME_DEFAULT.panel_bg, 1))
	testing.expect(t, ok, "panel drawn")
	_, ok = text_rect(&h.ui, "Choose one")
	testing.expect(t, ok, "title drawn")
	_, ok = text_rect(&h.ui, "row-title")
	testing.expect(t, ok, "row title drawn")
	_, ok = text_rect(&h.ui, "row-subtitle")
	testing.expect(t, ok, "row subtitle drawn")
	_, ok = text_rect(&h.ui, "badge")
	testing.expect(t, ok, "badge drawn")

	// Only visible rows are built; 208 px viewport with 28 px rows = ~8 rows.
	visible := 0
	for c in gui.commands(&h.ui) do if c.kind == .Text && c.text == "row-title" do visible += 1
	testing.expect(t, visible >= 7 && visible <= 10, "only visible rows built")

	// Wheel scroll moves the list and still keeps the panel in place.
	gui.input_scroll(&h.ui, 0, 120)
	before := panel.rect
	frame(&h)
	panel2, has2 := cmd_color(&h.ui, .Rect, alpha(w.DIALOG_THEME_DEFAULT.panel_bg, 1))
	testing.expect(t, has2 && panel2.rect == before, "panel stays put while scrolling")
	gui.input_scroll(&h.ui, 0, -120)
	frame(&h)
}

@(test)
dialog_button_click :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	confirm_props(&h)
	settle(t, &h)

	r, ok := text_rect(&h.ui, "Cancel")
	testing.expect(t, ok, "Cancel visible")
	res := click(&h, center(r))
	testing.expect_value(t, res, w.Dialog_Result{clicked = true, button_id = 10, button_index = 0, panel_rect = card_rect(&h)})
	testing.expect(t, res.panel_rect.w > 0, "the card is on screen")
	settle(t, &h)

	r, ok = text_rect(&h.ui, "Confirm")
	testing.expect(t, ok, "Confirm visible")
	res = click(&h, center(r))
	testing.expect_value(t, res, w.Dialog_Result{clicked = true, button_id = 11, button_index = 1, panel_rect = card_rect(&h)})
}

@(test)
dialog_enter_esc_and_tab :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	confirm_props(&h)
	settle(t, &h)

	// Primary button holds focus by default: Enter activates it.
	res := key(&h, keymap.K_ENTER)
	testing.expect_value(t, res, w.Dialog_Result{clicked = true, button_id = 11, button_index = 1, enter_pressed = true, panel_rect = card_rect(&h)})
	settle(t, &h)

	// Esc is reported without clicking.
	res = key(&h, keymap.K_ESCAPE)
	testing.expect_value(t, res, w.Dialog_Result{esc_pressed = true, panel_rect = card_rect(&h)})
	settle(t, &h)

	// Tab moves focus to the next button; Enter activates it.
	res = key(&h, keymap.K_TAB)
	testing.expect(t, !res.clicked && !res.esc_pressed, "Tab does not activate")
	res = key(&h, keymap.K_ENTER)
	testing.expect_value(t, res, w.Dialog_Result{clicked = true, button_id = 10, button_index = 0, enter_pressed = true, panel_rect = card_rect(&h)})
}

@(test)
dialog_scrim_click :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	confirm_props(&h)
	settle(t, &h)

	res := click(&h, {10, 10})
	testing.expect_value(t, res, w.Dialog_Result{scrim_clicked = true, panel_rect = card_rect(&h)})

	// A click on the panel itself is not a scrim click.
	panel, ok := cmd_color(&h.ui, .Rect, alpha(w.DIALOG_THEME_DEFAULT.panel_bg, 1))
	testing.expect(t, ok, "panel drawn")
	res = click(&h, {panel.rect.x + 8, panel.rect.y + 8})
	testing.expect(t, !res.scrim_clicked && !res.clicked, "panel absorbs click")
}

@(test)
dialog_opacity_fade :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	confirm_props(&h)
	h.props.opacity = 0.5
	settle(t, &h)

	theme := w.DIALOG_THEME_DEFAULT
	_, ok := cmd_color(&h.ui, .Rect, alpha(theme.scrim_bg, 0.5))
	testing.expect(t, ok, "scrim faded")
	_, ok = cmd_color(&h.ui, .Rect, alpha(theme.panel_bg, 0.5))
	testing.expect(t, ok, "panel faded")
	shadow, has_shadow := cmd_color(&h.ui, .Shadow, alpha(theme.panel_shadow.color, 0.5))
	testing.expect(t, has_shadow, "shadow faded")
	testing.expect_value(t, shadow.shadow.color, alpha(theme.panel_shadow.color, 0.5))

	h.props.opacity = 0
	frame(&h)
	// At opacity 0 the alpha channel is zero, so gui omits the Rect commands.
	for c in gui.commands(&h.ui) {
		if c.kind != .Rect do continue
		testing.expect(t, (u32(c.color) & 0xFF) == 0 && c.opacity == 0, "no opaque rect at opacity 0")
	}
}

@(test)
dialog_steady_frame_does_not_allocate :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	list_props(&h, 24)
	settle(t, &h)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		for _ in 0 ..< 5 do frame(&h)
		for i in 0 ..< 20 {
			gui.input_mouse_move(&h.ui, 100 + f32(i) * 10, 100 + f32(i) * 5)
			gui.input_scroll(&h.ui, 0, 20)
			frame(&h)
			key(&h, keymap.K_TAB)
			key(&h, keymap.K_ESCAPE)
		}
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
dialog_interactive_rows_and_nav_keys :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	list_props(&h, 3)
	h.rows[0].title = "First"
	h.rows[1].title = "Second"
	h.rows[2].title = "Third"
	h.props.rows_interactive = true
	h.props.rows[0].selected = true
	settle(t, &h)

	r1, ok := text_rect(&h.ui, "Second")
	testing.expect(t, ok, "second row painted")
	res := click(&h, center(r1))
	testing.expect(t, res.row_clicked, "clicking interactive row reports row_clicked")
	testing.expect_value(t, res.row_index, 1)

	res = key(&h, keymap.K_DOWN)
	testing.expect_value(t, res.nav_delta, 1)
	res = key(&h, keymap.K_UP)
	testing.expect_value(t, res.nav_delta, -1)
	res = key(&h, keymap.K_SPACE)
	testing.expect(t, res.space_pressed, "space reported")
}

@(test)
dialog_segmented_row_toggle :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	list_props(&h, 1)
	h.rows[0].title = "vite"
	h.rows[0].subtitle = "running"
	h.rows[0].has_toggle = true
	h.rows[0].toggle_on = false
	h.rows[0].toggle_on_label = "Keep"
	h.rows[0].toggle_off_label = "Kill"
	h.props.rows_interactive = true
	settle(t, &h)

	keep_r, ok := text_rect(&h.ui, "Keep")
	testing.expect(t, ok, "Keep segment painted")
	res := click(&h, center(keep_r))
	testing.expect(t, res.row_clicked && res.row_toggle_set && res.row_toggle_value, "clicking Keep sets toggle_value=true")
	testing.expect_value(t, res.row_index, 0)
}

@(test)
dialog_steals_focus_from_background_widget_even_on_reopen :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h)
	defer harness_destroy(t, &h)
	confirm_props(&h)

	run_with_bg :: proc(h: ^Harness, show_dialog: bool, focus_bg: bool) -> (bg_esc: bool, res: w.Dialog_Result) {
		gui.frame_begin(&h.ui, WIN.x, WIN.y, 0)
		gui.node_open(&h.ui, "root", {width = gui.px(WIN.x), height = gui.px(WIN.y)}, {})
		bg := gui.node_open(&h.ui, "bg_input", {width = gui.px(100), height = gui.px(30)}, {flags = {.Focusable}})
		if focus_bg do gui.focus_set(&h.ui, bg)
		bg_esc = gui.key_pressed(&h.ui, bg, keymap.K_ESCAPE)
		gui.node_close(&h.ui)
		if show_dialog do res = w.dialog(&h.ui, h.props, key = 1)
		gui.node_close(&h.ui)
		gui.frame_end(&h.ui)
		return
	}

	// Run two open/close cycles while a background node holds focus before each open.
	for _ in 0 ..< 2 {
		// Background widget takes focus when dialog is closed.
		_, _ = run_with_bg(&h, false, true)
		// Dialog opens over the background widget: must take focus.
		_, _ = run_with_bg(&h, true, false)

		gui.input_key(&h.ui, keymap.K_ESCAPE, true, {})
		gui.input_key(&h.ui, keymap.K_ESCAPE, false, {})
		bg_esc, res := run_with_bg(&h, true, false)

		testing.expect(t, !bg_esc, "background widget must not receive Esc while dialog is open")
		testing.expect(t, res.esc_pressed, "dialog must receive Esc even on reopen")
	}
}
