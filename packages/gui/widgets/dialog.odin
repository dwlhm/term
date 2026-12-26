package gui_widgets

// Generic centered dialog: confirm or list, over a modal scrim backdrop.
//
//	res := w.dialog(ui, {
//		title          = "Delete item?",
//		highlight_text = name,
//		body_text      = "This cannot be undone.",
//		buttons        = []w.Dialog_Button{{id = 1, label = "Cancel"}, {id = 2, label = "Delete", kind = .Danger}},
//		hints          = []w.Dialog_Hint{{label = "Confirm", key = "Enter"}, {label = "Close", key = "Esc"}},
//	})
//	if res.clicked do handle(res.button_id)
//	if res.esc_pressed || res.scrim_clicked do close()
//
// Contract notes:
//   - Zero Term concepts; the caller owns all strings, ids and state.
//   - Modal: pointer/wheel/Tab stay inside while the dialog is on screen.
//   - Tab/Shift+Tab moves focus across buttons (gui focus navigation). Enter
//     activates the focused button; Esc is reported. A scrim click is reported.
//   - The list is scrollable by wheel; only visible rows become nodes.
//   - No steady-state heap allocations.

import "base:runtime"
import "core:math"
import gui ".."
import keymap "../../keymap"

Dialog_Button_Kind :: enum u8 {
	Secondary,
	Primary,
	Danger,
}

Dialog_Button :: struct {
	id:    u64,
	label: string,
	kind:  Dialog_Button_Kind,
}

Dialog_Row :: struct {
	title:       string,
	subtitle:    string,
	badge:       string,
	badge_color: gui.Color,
	selected:    bool,
}

Dialog_Hint :: struct {
	label: string,
	key:   string,
}

Dialog_Theme :: struct {
	scrim_bg:             gui.Color,
	panel_bg:             gui.Color,
	panel_border:         gui.Color,
	panel_top_highlight:  gui.Color,
	panel_bottom_shade:   gui.Color,
	panel_shadow:         gui.Shadow,
	title_color:          gui.Color,
	body_color:           gui.Color,
	highlight_bg:         gui.Color,
	highlight_border:     gui.Color,
	highlight_text:       gui.Color,
	row_bg:               gui.Color,
	row_alt_bg:           gui.Color,
	row_hover_bg:         gui.Color,
	row_selected_bg:      gui.Color,
	row_text:             gui.Color,
	row_sub_text:         gui.Color,
	btn_bg:               gui.Color,
	btn_hover_bg:         gui.Color,
	btn_primary_bg:       gui.Color,
	btn_primary_hover_bg: gui.Color,
	btn_danger_bg:        gui.Color,
	btn_danger_hover_bg:  gui.Color,
	btn_text:             gui.Color,
	btn_primary_text:     gui.Color,
	keycap_bg:            gui.Color,
	keycap_text:          gui.Color,
	radius:               f32,
	width:                f32,
}

DIALOG_THEME_DEFAULT :: Dialog_Theme {
	scrim_bg             = 0x11111BCC, // Catppuccin Mocha crust, ~80%
	panel_bg             = 0x1E1E2EFF, // base
	panel_border         = 0x45475AFF, // surface1
	panel_top_highlight  = 0xFFFFFF1A, // 0.10
	panel_bottom_shade   = 0x00000059, // 0.35
	panel_shadow         = {offset = {0, 14}, blur = 36, spread = 0, color = 0x00000099},
	title_color          = 0xCDD6F4FF, // text
	body_color           = 0xA6ADC8FF, // subtext0
	highlight_bg         = 0x313244FF, // surface0
	highlight_border     = 0x585B70FF, // surface2
	highlight_text       = 0xF5E0DCFF, // rosewater
	row_bg               = 0x181825FF, // mantle
	row_alt_bg           = 0x1E1E2EFF, // base
	row_hover_bg         = 0x313244FF, // surface0
	row_selected_bg      = 0x313244FF, // surface0
	row_text             = 0xCDD6F4FF, // text
	row_sub_text         = 0xA6ADC8FF, // subtext0
	btn_bg               = 0x313244FF, // surface0
	btn_hover_bg         = 0x45475AFF, // surface1
	btn_primary_bg       = 0x89B4FAFF, // blue
	btn_primary_hover_bg = 0xB4BEFEFF, // lavender
	btn_danger_bg        = 0xF38BA8FF, // red
	btn_danger_hover_bg  = 0xEBA0ACFF, // maroon
	btn_text             = 0xCDD6F4FF, // text
	btn_primary_text     = 0x11111BFF, // crust
	keycap_bg            = 0x45475AFF, // surface1
	keycap_text          = 0xCDD6F4FF, // text
	radius               = 12,
	width                = 520,
}

Dialog_Props :: struct {
	title:            string,
	highlight_text:   string,
	body_text:        string,
	rows:             []Dialog_Row,
	rows_interactive: bool,
	buttons:          []Dialog_Button,
	hints:            []Dialog_Hint,
	opacity:          f32,
	theme:            Dialog_Theme,
}

Dialog_Result :: struct {
	clicked:       bool,
	button_id:     u64,
	button_index:  int,
	row_clicked:   bool,
	row_index:     int,
	nav_delta:     int,
	space_pressed: bool,
	esc_pressed:   bool,
	enter_pressed: bool,
	scrim_clicked: bool,
}

@(private = "file")
Dialog_State :: struct {
	scroll:       f32,
	focus_inited: bool,
}

@(private = "file")
PANEL_PAD_X :: f32(20)
@(private = "file")
PANEL_PAD_Y :: f32(16)
@(private = "file")
TITLE_H :: f32(24)
@(private = "file")
BODY_GAP :: f32(8)
@(private = "file")
HIGHLIGHT_H :: f32(30)
@(private = "file")
ROW_H :: f32(44)
@(private = "file")
ROW_GAP :: f32(4)
@(private = "file")
LIST_MAX_H :: f32(260)
@(private = "file")
BTN_H :: f32(32)
@(private = "file")
BTN_GAP :: f32(8)
@(private = "file")
BTN_PAD_X :: f32(14)
@(private = "file")
HINT_H :: f32(28)
@(private = "file")
SECTION_GAP :: f32(14)
@(private = "file")
SEP_H :: f32(1)
@(private = "file")
KEYCAP_H :: f32(20)
@(private = "file")
KEYCAP_PAD_X :: f32(6)
@(private = "file")
KEYCAP_RADIUS :: f32(4)

@(private = "file")
theme_resolve :: proc(t: Dialog_Theme) -> Dialog_Theme {
	t := t
	z := Dialog_Theme{}
	def := DIALOG_THEME_DEFAULT
	if t.scrim_bg == z.scrim_bg do t.scrim_bg = def.scrim_bg
	if t.panel_bg == z.panel_bg do t.panel_bg = def.panel_bg
	if t.panel_border == z.panel_border do t.panel_border = def.panel_border
	if t.panel_top_highlight == z.panel_top_highlight do t.panel_top_highlight = def.panel_top_highlight
	if t.panel_bottom_shade == z.panel_bottom_shade do t.panel_bottom_shade = def.panel_bottom_shade
	if t.panel_shadow.color == z.panel_shadow.color && t.panel_shadow.blur == 0 && t.panel_shadow.offset == {} && t.panel_shadow.spread == 0 {
		t.panel_shadow = def.panel_shadow
	}
	if t.title_color == z.title_color do t.title_color = def.title_color
	if t.body_color == z.body_color do t.body_color = def.body_color
	if t.highlight_bg == z.highlight_bg do t.highlight_bg = def.highlight_bg
	if t.highlight_border == z.highlight_border do t.highlight_border = def.highlight_border
	if t.highlight_text == z.highlight_text do t.highlight_text = def.highlight_text
	if t.row_bg == z.row_bg do t.row_bg = def.row_bg
	if t.row_alt_bg == z.row_alt_bg do t.row_alt_bg = def.row_alt_bg
	if t.row_hover_bg == z.row_hover_bg do t.row_hover_bg = def.row_hover_bg
	if t.row_selected_bg == z.row_selected_bg do t.row_selected_bg = def.row_selected_bg
	if t.row_text == z.row_text do t.row_text = def.row_text
	if t.row_sub_text == z.row_sub_text do t.row_sub_text = def.row_sub_text
	if t.btn_bg == z.btn_bg do t.btn_bg = def.btn_bg
	if t.btn_hover_bg == z.btn_hover_bg do t.btn_hover_bg = def.btn_hover_bg
	if t.btn_primary_bg == z.btn_primary_bg do t.btn_primary_bg = def.btn_primary_bg
	if t.btn_primary_hover_bg == z.btn_primary_hover_bg do t.btn_primary_hover_bg = def.btn_primary_hover_bg
	if t.btn_danger_bg == z.btn_danger_bg do t.btn_danger_bg = def.btn_danger_bg
	if t.btn_danger_hover_bg == z.btn_danger_hover_bg do t.btn_danger_hover_bg = def.btn_danger_hover_bg
	if t.btn_text == z.btn_text do t.btn_text = def.btn_text
	if t.btn_primary_text == z.btn_primary_text do t.btn_primary_text = def.btn_primary_text
	if t.keycap_bg == z.keycap_bg do t.keycap_bg = def.keycap_bg
	if t.keycap_text == z.keycap_text do t.keycap_text = def.keycap_text
	if t.radius == 0 do t.radius = def.radius
	if t.width == 0 do t.width = def.width
	return t
}

@(private = "file")
alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	a := clamp(a, 0, 1)
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(clamp(base * a, 0, 1) * 255))
}

@(private = "file")
text_width :: proc(ui: ^gui.Ui, s: string, font_size: f32) -> f32 {
	if len(s) == 0 do return 0
	return gui.measure_text(ui, s, font_size).x
}

@(private = "file")
btn_width :: proc(ui: ^gui.Ui, label: string) -> f32 {
	return max(64, text_width(ui, label, 12) + BTN_PAD_X * 2)
}

@(private = "file")
row_list_height :: proc(count: int) -> f32 {
	if count <= 0 do return 0
	h := f32(count) * ROW_H + f32(max(count - 1, 0)) * ROW_GAP
	return min(h, LIST_MAX_H)
}

@(private = "file")
panel_height :: proc(props: Dialog_Props) -> f32 {
	h: f32 = PANEL_PAD_Y * 2
	if len(props.title) > 0 do h += TITLE_H
	if len(props.highlight_text) > 0 {
		if len(props.title) > 0 do h += BODY_GAP
		h += HIGHLIGHT_H
	}
	if len(props.body_text) > 0 {
		if len(props.title) > 0 || len(props.highlight_text) > 0 do h += BODY_GAP
		h += 18
	}
	if len(props.rows) > 0 {
		h += SECTION_GAP
		h += row_list_height(len(props.rows))
	}
	if len(props.buttons) > 0 {
		h += SECTION_GAP
		h += BTN_H
	}
	if len(props.hints) > 0 {
		h += SECTION_GAP
		h += SEP_H + 10 + HINT_H
	}
	return h
}

@(private = "file")
draw_label :: proc(ui: ^gui.Ui, name: string, s: string, color: gui.Color, font_size: f32, w, h: f32, bold := false, key: u64 = 0, loc := #caller_location) {
	style := gui.Style{width = gui.px(w), height = gui.px(h), shrink = 0}
	vis := gui.Visual{text_color = color, font_size = font_size}
	if bold do vis.font_weight = .Semi_Bold
	gui.node_open(ui, name, style, vis, s, key = key, loc = loc)
	gui.node_close(ui)
}

@(private = "file")
dialog_button :: proc(ui: ^gui.Ui, b: Dialog_Button, index: int, theme: Dialog_Theme, opacity: f32, default_focus: bool, st: ^Dialog_State) -> (clicked, enter_pressed, esc_pressed, space_pressed: bool, nav_delta: int) {
	bg := theme.btn_bg
	hover_bg := theme.btn_hover_bg
	text_col := theme.btn_text
	switch b.kind {
	case .Secondary:
	case .Primary:
		bg = theme.btn_primary_bg
		hover_bg = theme.btn_primary_hover_bg
		text_col = theme.btn_primary_text
	case .Danger:
		bg = theme.btn_danger_bg
		hover_bg = theme.btn_danger_hover_bg
		text_col = theme.btn_primary_text
	}

	style := gui.Style {
		height          = gui.px(BTN_H),
		padding         = {left = gui.px(BTN_PAD_X), right = gui.px(BTN_PAD_X), top = gui.px(0), bottom = gui.px(0)},
		align_items     = .Center,
		justify = .Center,
	}
	vis := gui.Visual {
		bg            = alpha(bg, opacity),
		top_highlight = alpha(0xFFFFFF24, opacity),
		bottom_shade  = alpha(0x00000040, opacity),
		radius        = 6,
		text_color    = alpha(text_col, opacity),
		font_size     = 12,
		cursor        = .Pointer,
		flags         = {.Hit, .Focusable},
		font_weight   = .Semi_Bold,
	}
	n := gui.node_open(ui, "dialog_btn", style, vis, b.label, key = u64(index + 1))
	r := gui.response(ui, n)
	if default_focus && (!st.focus_inited || ui.focus == 0) {
		gui.focus_set(ui, n)
	}
	if .Hovered in r do vis.bg = alpha(hover_bg, opacity)
	if .Pressed in r do vis.bg = alpha(hover_bg, opacity)
	if .Focus_Visible in r {
		vis.border_color = alpha(theme.highlight_text, opacity)
		vis.border_width = 1
	}
	if .Focused in r {
		if gui.key_pressed(ui, n, keymap.K_ENTER) {
			clicked = true
			enter_pressed = true
		}
		if gui.key_pressed(ui, n, keymap.K_ESCAPE) {
			esc_pressed = true
		}
		if gui.key_pressed(ui, n, keymap.K_SPACE) {
			space_pressed = true
		}
		if gui.key_pressed(ui, n, keymap.K_DOWN) {
			nav_delta = 1
		} else if gui.key_pressed(ui, n, keymap.K_UP) {
			nav_delta = -1
		}
	}
	if .Clicked in r do clicked = true
	gui.node_set_visual(ui, n, vis)
	gui.node_close(ui)
	return
}

dialog :: proc(ui: ^gui.Ui, props: Dialog_Props, key: u64 = 0, loc := #caller_location) -> (res: Dialog_Result) {
	theme := theme_resolve(props.theme)
	// opacity is clamped to [0, 1]: 0 = fully transparent, 1 = opaque.
	opacity := clamp(props.opacity, 0, 1)

	backdrop_style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(0)},
		width    = gui.px(ui.width),
		height   = gui.px(ui.height),
	}
	root := gui.node_open(ui, "dialog", backdrop_style, {bg = alpha(theme.scrim_bg, opacity), flags = {.Hit, .Modal}}, key = key, loc = loc)
	defer gui.node_close(ui)
	r := gui.response(ui, root)
	if .Clicked in r do res.scrim_clicked = true

	st := gui.state(ui, root, Dialog_State)
	if st == nil do return

	pw := min(theme.width, max(120, ui.width - 32))
	ph := panel_height(props)
	px := (ui.width - pw) * 0.5
	py := max(48, ui.height * 0.2)

	panel_style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(px), top = gui.px(py)},
		width    = gui.px(pw),
		height   = gui.px(ph),
		padding  = {left = gui.px(PANEL_PAD_X), right = gui.px(PANEL_PAD_X), top = gui.px(PANEL_PAD_Y), bottom = gui.px(PANEL_PAD_Y)},
		direction = .Column,
	}
	panel_flags: gui.Node_Flags = {.Hit, .Clip}
	if len(props.buttons) == 0 do panel_flags += {.Focusable}
	panel_vis := gui.Visual {
		bg            = alpha(theme.panel_bg, opacity),
		top_highlight = alpha(theme.panel_top_highlight, opacity),
		bottom_shade  = alpha(theme.panel_bottom_shade, opacity),
		border_color  = alpha(theme.panel_border, opacity),
		border_width  = 1,
		radius        = theme.radius,
		shadow        = {offset = theme.panel_shadow.offset, blur = theme.panel_shadow.blur, spread = theme.panel_shadow.spread, color = alpha(theme.panel_shadow.color, opacity)},
		flags         = panel_flags,
	}
	panel := gui.node_open(ui, "dialog_panel", panel_style, panel_vis)
	defer gui.node_close(ui)
	if len(props.buttons) == 0 && (!st.focus_inited || ui.focus == 0) {
		gui.focus_set(ui, panel)
		st.focus_inited = true
	}

	content_w := max(0, pw - PANEL_PAD_X * 2)

	// Esc and Enter when focus is on the backdrop/panel (no buttons, or focus
	// moved there). Button-focused Enter/Esc are reported in dialog_button.
	if gui.key_pressed(ui, root, keymap.K_ESCAPE) || gui.key_pressed(ui, panel, keymap.K_ESCAPE) {
		res.esc_pressed = true
	}
	if gui.key_pressed(ui, root, keymap.K_ENTER) || gui.key_pressed(ui, panel, keymap.K_ENTER) {
		res.enter_pressed = true
	}
	if gui.key_pressed(ui, root, keymap.K_SPACE) || gui.key_pressed(ui, panel, keymap.K_SPACE) {
		res.space_pressed = true
	}
	if gui.key_pressed(ui, root, keymap.K_DOWN) || gui.key_pressed(ui, panel, keymap.K_DOWN) {
		res.nav_delta = 1
	} else if gui.key_pressed(ui, root, keymap.K_UP) || gui.key_pressed(ui, panel, keymap.K_UP) {
		res.nav_delta = -1
	}

	if len(props.title) > 0 {
		draw_label(ui, "dialog_title", props.title, alpha(theme.title_color, opacity), 16, content_w, TITLE_H, true)
	}

	if len(props.highlight_text) > 0 {
		if len(props.title) > 0 {
			gui.node_open(ui, "dialog_gap_hl", {height = gui.px(BODY_GAP), width = gui.px(1), shrink = 0}, {}); gui.node_close(ui)
		}
		hl_style := gui.Style {
			width           = gui.px(content_w),
			height          = gui.px(HIGHLIGHT_H),
			padding         = {left = gui.px(10), right = gui.px(10), top = gui.px(6), bottom = gui.px(6)},
			align_items     = .Center,
			shrink          = 0,
		}
		hl_vis := gui.Visual {
			bg           = alpha(theme.highlight_bg, opacity),
			border_color = alpha(theme.highlight_border, opacity),
			border_width = 1,
			radius       = 6,
		}
		gui.node_open(ui, "dialog_hl", hl_style, hl_vis)
		draw_label(ui, "dialog_hl_text", props.highlight_text, alpha(theme.highlight_text, opacity), 12, max(0, content_w - 22), 18, false)
		gui.node_close(ui)
	}

	if len(props.body_text) > 0 {
		if len(props.title) > 0 || len(props.highlight_text) > 0 {
			gui.node_open(ui, "dialog_gap_body", {height = gui.px(BODY_GAP), width = gui.px(1), shrink = 0}, {}); gui.node_close(ui)
		}
		draw_label(ui, "dialog_body", props.body_text, alpha(theme.body_color, opacity), 12, content_w, 18, false)
	}

	// Rows list (scrollable)
	if len(props.rows) > 0 {
		gui.node_open(ui, "dialog_gap_rows", {height = gui.px(SECTION_GAP), width = gui.px(1), shrink = 0}, {}); gui.node_close(ui)
		list_h := row_list_height(len(props.rows))
		total_h := f32(len(props.rows)) * ROW_H + f32(max(len(props.rows)-1, 0)) * ROW_GAP
		max_scroll := max(0, total_h - list_h)

		list_style := gui.Style {
			width     = gui.px(content_w),
			height    = gui.px(list_h),
			direction = .Column,
			overflow  = {.Hidden, .Hidden},
			shrink    = 0,
		}
		list_node := gui.node_open(ui, "dialog_rows", list_style, {flags = {.Clip}})
		st.scroll += gui.scroll_delta(ui, list_node).y
		st.scroll = clamp(st.scroll, 0, max_scroll)

		content_style := gui.Style {
			direction = .Column,
			width     = gui.px(content_w),
			height    = gui.px(total_h),
			shrink    = 0,
			row_gap   = gui.px(ROW_GAP),
			inset     = {top = gui.px(-st.scroll)},
		}
		gui.node_open(ui, "dialog_rows_content", content_style, {})
		// Render only visible rows.
		first := 0
		last := len(props.rows)
		if total_h > list_h {
			first = clamp(int(math.floor(st.scroll / (ROW_H + ROW_GAP))), 0, len(props.rows))
			last = clamp(int(math.ceil((st.scroll + list_h) / (ROW_H + ROW_GAP))) + 1, 0, len(props.rows))
		}
		// Top spacer
		if first > 0 {
			sp_h := f32(first) * (ROW_H + ROW_GAP)
			gui.node_open(ui, "dialog_rows_top_sp", {height = gui.px(sp_h), width = gui.px(1), shrink = 0}, {})
			gui.node_close(ui)
		}
		for i in first..<last {
			row := props.rows[i]
			row_bg := theme.row_bg
			if i % 2 == 1 do row_bg = theme.row_alt_bg
			if row.selected do row_bg = theme.row_selected_bg
			row_style := gui.Style {
				width           = gui.px(content_w),
				height          = gui.px(ROW_H),
				padding         = {left = gui.px(10), right = gui.px(10), top = gui.px(6), bottom = gui.px(6)},
				direction       = .Column,
				justify = .Center,
				shrink          = 0,
			}
			row_vis := gui.Visual{bg = alpha(row_bg, opacity), radius = 6}
			if row.selected {
				row_vis.border_color = alpha(theme.highlight_border, opacity)
				row_vis.border_width = 1
			}
			if props.rows_interactive {
				row_vis.flags = {.Hit}
				row_vis.cursor = .Pointer
			}
			rn := gui.node_open(ui, "dialog_row", row_style, row_vis, key = u64(i + 1))
			if props.rows_interactive {
				rr := gui.response(ui, rn)
				if .Hovered in rr {
					row_vis.bg = alpha(theme.row_hover_bg, opacity)
					gui.node_set_visual(ui, rn, row_vis)
				}
				if .Clicked in rr {
					res.row_clicked = true
					res.row_index = i
				}
			}
			// Title line with optional badge.
			title_line_style := gui.Style {
				direction   = .Row,
				align_items = .Center,
				column_gap  = gui.px(8),
				width       = gui.px(max(0, content_w - 20)),
				height      = gui.px(16),
				shrink      = 0,
			}
			gui.node_open(ui, "dialog_row_top", title_line_style, {})
			draw_label(ui, "dialog_row_title", row.title, alpha(theme.row_text, opacity), 12, max(40, text_width(ui, row.title, 12)), 16, false)
			if len(row.badge) > 0 {
				bc := row.badge_color
				if bc == 0 do bc = theme.highlight_text
				bw := max(24, text_width(ui, row.badge, 10) + 12)
				badge_style := gui.Style {
					width           = gui.px(bw),
					height          = gui.px(16),
					align_items     = .Center,
					justify = .Center,
					padding         = {left = gui.px(6), right = gui.px(6)},
					shrink          = 0,
				}
				gui.node_open(ui, "dialog_row_badge", badge_style, {bg = alpha(theme.keycap_bg, opacity), radius = 4, text_color = alpha(bc, opacity), font_size = 10}, row.badge)
				gui.node_close(ui)
			}
			gui.node_close(ui) // row_top
			if len(row.subtitle) > 0 {
				draw_label(ui, "dialog_row_sub", row.subtitle, alpha(theme.row_sub_text, opacity), 10, max(0, content_w - 20), 14, false)
			}
			gui.node_close(ui) // row
		}
		// Bottom spacer
		if last < len(props.rows) {
			sp_h := f32(len(props.rows)-last) * (ROW_H + ROW_GAP)
			gui.node_open(ui, "dialog_rows_bot_sp", {height = gui.px(sp_h), width = gui.px(1), shrink = 0}, {})
			gui.node_close(ui)
		}
		gui.node_close(ui) // content
		gui.node_close(ui) // list
	}

	// Buttons
	if len(props.buttons) > 0 {
		gui.node_open(ui, "dialog_gap_btns", {height = gui.px(SECTION_GAP), width = gui.px(1), shrink = 0}, {}); gui.node_close(ui)
		btn_row_style := gui.Style {
			width           = gui.px(content_w),
			height          = gui.px(BTN_H),
			direction       = .Row,
			justify = .End,
			align_items     = .Center,
			column_gap      = gui.px(BTN_GAP),
			shrink          = 0,
		}
		gui.node_open(ui, "dialog_btn_row", btn_row_style, {})
		// Pick default focus: first Primary, else last button.
		default_idx := len(props.buttons) - 1
		for b, i in props.buttons {
			if b.kind == .Primary {
				default_idx = i
				break
			}
		}
		for b, i in props.buttons {
			clicked, enter_pressed, esc_pressed, space_pressed, nav_delta := dialog_button(ui, b, i, theme, opacity, i == default_idx, st)
			if clicked {
				res.clicked = true
				res.button_id = b.id
				res.button_index = i
				res.enter_pressed = enter_pressed
			}
			if esc_pressed do res.esc_pressed = true
			if space_pressed do res.space_pressed = true
			if nav_delta != 0 do res.nav_delta = nav_delta
		}
		st.focus_inited = true
		gui.node_close(ui) // btn_row
	}

	// Hints
	if len(props.hints) > 0 {
		gui.node_open(ui, "dialog_gap_hints", {height = gui.px(SECTION_GAP), width = gui.px(1), shrink = 0}, {}); gui.node_close(ui)
		// separator
		sep_style := gui.Style{width = gui.px(content_w), height = gui.px(SEP_H), shrink = 0}
		gui.node_open(ui, "dialog_sep", sep_style, {bg = alpha(theme.panel_border, opacity)})
		gui.node_close(ui)
		gui.node_open(ui, "dialog_gap_hints2", {height = gui.px(10), width = gui.px(1), shrink = 0}, {}); gui.node_close(ui)

		hints_style := gui.Style {
			width       = gui.px(content_w),
			height      = gui.px(HINT_H),
			direction   = .Row,
			align_items = .Center,
			column_gap  = gui.px(14),
			shrink      = 0,
		}
		gui.node_open(ui, "dialog_hints", hints_style, {})
		for hnt, i in props.hints {
			hint_style := gui.Style{direction = .Row, align_items = .Center, column_gap = gui.px(6), height = gui.px(KEYCAP_H), shrink = 0}
			gui.node_open(ui, "dialog_hint", hint_style, {}, key = u64(i + 1))
			if len(hnt.key) > 0 {
				kw := max(20, text_width(ui, hnt.key, 10) + KEYCAP_PAD_X * 2)
				keycap_style := gui.Style{width = gui.px(kw), height = gui.px(KEYCAP_H), align_items = .Center, justify = .Center, padding = {left = gui.px(KEYCAP_PAD_X), right = gui.px(KEYCAP_PAD_X)}, shrink = 0}
				gui.node_open(ui, "dialog_keycap", keycap_style, {bg = alpha(theme.keycap_bg, opacity), radius = KEYCAP_RADIUS, text_color = alpha(theme.keycap_text, opacity), font_size = 10, top_highlight = alpha(0xFFFFFF1F, opacity), bottom_shade = alpha(0x00000066, opacity)}, hnt.key)
				gui.node_close(ui)
			}
			if len(hnt.label) > 0 {
				draw_label(ui, "dialog_hint_lbl", hnt.label, alpha(theme.body_color, opacity), 11, max(10, text_width(ui, hnt.label, 11)), KEYCAP_H, false)
			}
			gui.node_close(ui)
		}
		gui.node_close(ui) // hints
	}

	return
}


