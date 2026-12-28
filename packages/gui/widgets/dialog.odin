package gui_widgets

// Generic centered two-part dialog aligned with FocusKillConfirm (9m):
//   - Upper rounded card (Surface0, 16px radius, Gaussian shadow, inner bevel)
//     holding title, body, optional highlight callout, and optional recessed
//     list container (Base, 10px radius) with compact rows & segmented toggle.
//   - Lower right-aligned floating pill action bar (34px tall, 17px radius)
//     holding ghost/secondary/primary/danger pill buttons with inline keycaps.
//
// Zero Term concepts; no steady-state heap allocations.

import "core:math"
import gui ".."
import keymap "../../keymap"

Dialog_Button_Kind :: enum u8 {
	Secondary,
	Primary,
	Danger,
	Ghost,
}

Dialog_Button :: struct {
	id:     u64,
	label:  string,
	keycap: string, // optional inline pill keycap (e.g. "esc", "↵")
	kind:   Dialog_Button_Kind,
}

Dialog_Row :: struct {
	title:            string,
	icon:             gui.Image_Ref, // key != 0 draws a round icon beside title
	subtitle:         string,
	badge:            string,
	badge_color:      gui.Color,
	selected:         bool,
	has_toggle:       bool,
	toggle_on:        bool,   // true = left segment (e.g. Keep), false = right segment (e.g. Kill)
	toggle_on_label:  string, // default "On"
	toggle_off_label: string, // default "Off"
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
	list_bg:              gui.Color,
	list_border:          gui.Color,
	list_top_shade:       gui.Color, // recessed inner top shadow
	list_bottom_hl:       gui.Color, // recessed inner bottom catch-light
	row_bg:               gui.Color,
	row_alt_bg:           gui.Color,
	row_hover_bg:         gui.Color,
	row_selected_bg:      gui.Color,
	row_text:             gui.Color,
	row_sub_text:         gui.Color,
	seg_track_bg:         gui.Color,
	seg_on_bg:            gui.Color,
	seg_on_text:          gui.Color,
	seg_off_bg:           gui.Color,
	seg_off_text:         gui.Color,
	seg_idle_text:        gui.Color,
	bar_bg:               gui.Color,
	bar_border:           gui.Color,
	bar_top_highlight:    gui.Color,
	bar_shadow:           gui.Shadow,
	btn_bg:               gui.Color,
	btn_hover_bg:         gui.Color,
	btn_ghost_text:       gui.Color,
	btn_ghost_hover_bg:   gui.Color,
	btn_primary_bg:       gui.Color,
	btn_primary_hover_bg: gui.Color,
	btn_danger_bg:        gui.Color,
	btn_danger_hover_bg:  gui.Color,
	btn_text:             gui.Color,
	btn_primary_text:     gui.Color,
	keycap_bg:            gui.Color,
	keycap_on_accent_bg:  gui.Color,
	keycap_text:          gui.Color,
	radius:               f32,
	width:                f32,
}

DIALOG_THEME_DEFAULT :: Dialog_Theme {
	scrim_bg             = 0x11111B99, // Catppuccin Mocha crust, 60%
	panel_bg             = 0x313244FF, // surface0 (#313244)
	panel_border         = 0xFFFFFF0F, // rgba(255,255,255,0.06)
	panel_top_highlight  = 0xFFFFFF1A, // rgba(255,255,255,0.10)
	panel_bottom_shade   = 0x00000059, // rgba(0,0,0,0.35)
	panel_shadow         = {offset = {0, 20}, blur = 56, spread = 0, color = 0x00000099},
	title_color          = 0xCDD6F4FF, // text (#cdd6f4)
	body_color           = 0xBAC2DEFF, // subtext1 (#bac2de)
	highlight_bg         = 0x1E1E2EFF, // base (#1e1e2e)
	highlight_border     = 0xFFFFFF0F,
	highlight_text       = 0xF5E0DCFF, // rosewater
	list_bg              = 0x1E1E2EFF, // base (#1e1e2e)
	list_border          = 0x00000040, // recessed edge
	list_top_shade       = 0x00000066, // sunken inner shadow at top
	list_bottom_hl       = 0xFFFFFF1A, // sunken catch-light at bottom
	row_bg               = 0x00000000, // transparent inside list_bg
	row_alt_bg           = 0x00000000,
	row_hover_bg         = 0xFFFFFF0A,
	row_selected_bg      = 0xFFFFFF12,
	row_text             = 0xCDD6F4FF, // text
	row_sub_text         = 0xA6ADC8FF, // subtext0 (#a6adc8)
	seg_track_bg         = 0x313244FF, // surface0
	seg_on_bg            = 0x585B70FF, // surface2 (#585b70)
	seg_on_text          = 0xCDD6F4FF, // text
	seg_off_bg           = 0xF38BA8FF, // red (#f38ba8)
	seg_off_text         = 0x11111BFF, // crust (#11111b)
	seg_idle_text        = 0xA6ADC8FF, // subtext0
	bar_bg               = 0x313244FF, // surface0
	bar_border           = 0xFFFFFF0F,
	bar_top_highlight    = 0xFFFFFF14, // rgba(255,255,255,0.08)
	bar_shadow           = {offset = {0, 2}, blur = 8, spread = 0, color = 0x00000066},
	btn_bg               = 0x45475AFF, // surface1 (#45475a)
	btn_hover_bg         = 0x585B70FF, // surface2
	btn_ghost_text       = 0xBAC2DEFF, // subtext1
	btn_ghost_hover_bg   = 0xFFFFFF14,
	btn_primary_bg       = 0x89B4FAFF, // blue (#89b4fa)
	btn_primary_hover_bg = 0xB4BEFEFF, // lavender
	btn_danger_bg        = 0xF38BA8FF, // red (#f38ba8)
	btn_danger_hover_bg  = 0xEBA0ACFF, // maroon
	btn_text             = 0xCDD6F4FF, // text
	btn_primary_text     = 0x11111BFF, // crust
	keycap_bg            = 0x313244FF, // surface0
	keycap_on_accent_bg  = 0x11111B2E, // rgba(17,17,27,0.18)
	keycap_text          = 0xCDD6F4FF, // text
	radius               = 16,
	width                = 420,
}

Dialog_Props :: struct {
	title:            string,
	highlight_text:   string,
	body_text:        string,
	rows:             []Dialog_Row,
	rows_interactive: bool,
	buttons:          []Dialog_Button,
	hints:            []Dialog_Hint, // optional legacy hints (unused when buttons carry keycaps)
	opacity:          f32,
	offset_y:         f32,           // vertical spring offset in px (positive shifts downward)
	non_interactive:  bool,          // true while fading out: no modal hit/focus trap
	theme:            Dialog_Theme,
}

Dialog_Result :: struct {
	clicked:          bool,
	button_id:        u64,
	button_index:     int,
	row_clicked:      bool,
	row_index:        int,
	row_toggle_set:   bool, // true when a specific toggle segment was clicked
	row_toggle_value: bool, // target state of the clicked toggle segment
	nav_delta:        int,
	space_pressed:    bool,
	esc_pressed:      bool,
	enter_pressed:    bool,
	scrim_clicked:    bool,
}

@(private = "file")
Dialog_State :: struct {
	scroll: f32,
}

@(private = "file")
PANEL_PAD :: f32(16)
@(private = "file")
TITLE_H :: f32(20)
@(private = "file")
BODY_H :: f32(17)
@(private = "file")
HEADER_GAP :: f32(3)
@(private = "file")
SECTION_GAP :: f32(12)
@(private = "file")
HIGHLIGHT_H :: f32(28)
@(private = "file")
LIST_PAD_Y :: f32(6)
@(private = "file")
LIST_PAD_X :: f32(10)
@(private = "file")
ROW_H :: f32(28)
@(private = "file")
ROW_ICON_SIZE :: f32(16)
@(private = "file")
LIST_MAX_H :: f32(208)
@(private = "file")
SEG_H :: f32(22)
@(private = "file")
SEG_BTN_W :: f32(42)
@(private = "file")
SEG_BTN_H :: f32(18)
@(private = "file")
BAR_GAP :: f32(8)
@(private = "file")
BAR_H :: f32(34)
@(private = "file")
BTN_H :: f32(28)
@(private = "file")
KEYCAP_H :: f32(18)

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
	if t.list_bg == z.list_bg do t.list_bg = def.list_bg
	if t.list_border == z.list_border do t.list_border = def.list_border
	if t.list_top_shade == z.list_top_shade do t.list_top_shade = def.list_top_shade
	if t.list_bottom_hl == z.list_bottom_hl do t.list_bottom_hl = def.list_bottom_hl
	if t.row_hover_bg == z.row_hover_bg do t.row_hover_bg = def.row_hover_bg
	if t.row_selected_bg == z.row_selected_bg do t.row_selected_bg = def.row_selected_bg
	if t.row_text == z.row_text do t.row_text = def.row_text
	if t.row_sub_text == z.row_sub_text do t.row_sub_text = def.row_sub_text
	if t.seg_track_bg == z.seg_track_bg do t.seg_track_bg = def.seg_track_bg
	if t.seg_on_bg == z.seg_on_bg do t.seg_on_bg = def.seg_on_bg
	if t.seg_on_text == z.seg_on_text do t.seg_on_text = def.seg_on_text
	if t.seg_off_bg == z.seg_off_bg do t.seg_off_bg = def.seg_off_bg
	if t.seg_off_text == z.seg_off_text do t.seg_off_text = def.seg_off_text
	if t.seg_idle_text == z.seg_idle_text do t.seg_idle_text = def.seg_idle_text
	if t.bar_bg == z.bar_bg do t.bar_bg = def.bar_bg
	if t.bar_border == z.bar_border do t.bar_border = def.bar_border
	if t.bar_top_highlight == z.bar_top_highlight do t.bar_top_highlight = def.bar_top_highlight
	if t.bar_shadow.color == z.bar_shadow.color && t.bar_shadow.blur == 0 && t.bar_shadow.offset == {} && t.bar_shadow.spread == 0 {
		t.bar_shadow = def.bar_shadow
	}
	if t.btn_bg == z.btn_bg do t.btn_bg = def.btn_bg
	if t.btn_hover_bg == z.btn_hover_bg do t.btn_hover_bg = def.btn_hover_bg
	if t.btn_ghost_text == z.btn_ghost_text do t.btn_ghost_text = def.btn_ghost_text
	if t.btn_ghost_hover_bg == z.btn_ghost_hover_bg do t.btn_ghost_hover_bg = def.btn_ghost_hover_bg
	if t.btn_primary_bg == z.btn_primary_bg do t.btn_primary_bg = def.btn_primary_bg
	if t.btn_primary_hover_bg == z.btn_primary_hover_bg do t.btn_primary_hover_bg = def.btn_primary_hover_bg
	if t.btn_danger_bg == z.btn_danger_bg do t.btn_danger_bg = def.btn_danger_bg
	if t.btn_danger_hover_bg == z.btn_danger_hover_bg do t.btn_danger_hover_bg = def.btn_danger_hover_bg
	if t.btn_text == z.btn_text do t.btn_text = def.btn_text
	if t.btn_primary_text == z.btn_primary_text do t.btn_primary_text = def.btn_primary_text
	if t.keycap_bg == z.keycap_bg do t.keycap_bg = def.keycap_bg
	if t.keycap_on_accent_bg == z.keycap_on_accent_bg do t.keycap_on_accent_bg = def.keycap_on_accent_bg
	if t.keycap_text == z.keycap_text do t.keycap_text = def.keycap_text
	if t.radius == 0 do t.radius = def.radius
	if t.width == 0 do t.width = def.width
	return t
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
row_list_height :: proc(count: int) -> f32 {
	if count <= 0 do return 0
	return min(f32(count) * ROW_H, LIST_MAX_H)
}

@(private = "file")
card_height :: proc(props: Dialog_Props) -> f32 {
	h: f32 = PANEL_PAD * 2
	has_header := len(props.title) > 0 || len(props.body_text) > 0
	if len(props.title) > 0 do h += TITLE_H
	if len(props.body_text) > 0 {
		if len(props.title) > 0 do h += HEADER_GAP
		h += BODY_H
	}
	if len(props.highlight_text) > 0 {
		if has_header do h += SECTION_GAP
		h += HIGHLIGHT_H
	}
	if len(props.rows) > 0 {
		if has_header || len(props.highlight_text) > 0 do h += SECTION_GAP
		h += LIST_PAD_Y * 2 + row_list_height(len(props.rows))
	}
	return h
}

@(private = "file")
dialog_pill_button :: proc(
	ui: ^gui.Ui,
	b: Dialog_Button,
	index: int,
	theme: Dialog_Theme,
	opacity: f32,
) -> (node: u32, focused, clicked, enter_pressed, esc_pressed, space_pressed: bool, nav_delta: int) {
	bg: gui.Color = theme.btn_bg
	hover_bg: gui.Color = theme.btn_hover_bg
	text_col: gui.Color = theme.btn_text
	keycap_bg: gui.Color = theme.keycap_bg
	keycap_txt: gui.Color = theme.keycap_text
	weight: gui.Font_Weight = .Medium

	switch b.kind {
	case .Ghost:
		bg = 0
		hover_bg = theme.btn_ghost_hover_bg
		text_col = theme.btn_ghost_text
		weight = .Regular
	case .Secondary:
		bg = theme.btn_bg
		hover_bg = theme.btn_hover_bg
		text_col = theme.btn_text
		keycap_bg = theme.keycap_bg
		keycap_txt = theme.keycap_text
	case .Primary:
		bg = theme.btn_primary_bg
		hover_bg = theme.btn_primary_hover_bg
		text_col = theme.btn_primary_text
		keycap_bg = theme.keycap_on_accent_bg
		keycap_txt = theme.btn_primary_text
		weight = .Semi_Bold
	case .Danger:
		bg = theme.btn_danger_bg
		hover_bg = theme.btn_danger_hover_bg
		text_col = theme.btn_primary_text
		keycap_bg = theme.keycap_on_accent_bg
		keycap_txt = theme.btn_primary_text
		weight = .Semi_Bold
	}

	has_kc := len(b.keycap) > 0
	pad_r := f32(5) if has_kc else f32(12)
	style := gui.Style {
		height      = gui.px(BTN_H),
		padding     = {left = gui.px(12), right = gui.px(pad_r)},
		direction   = .Row,
		align_items = .Center,
		justify     = .Center,
		column_gap  = gui.px(7),
		shrink      = 0,
	}
	vis := gui.Visual {
		bg     = alpha(bg, opacity) if bg != 0 else 0,
		radius = BTN_H * 0.5,
		cursor = .Pointer,
		flags  = {.Hit, .Focusable},
	}
	if b.kind != .Ghost {
		vis.top_highlight = alpha(0xFFFFFF33 if (b.kind == .Primary || b.kind == .Danger) else 0xFFFFFF24, opacity)
		vis.bottom_shade = alpha(0x0000004D, opacity)
		vis.shadow = {offset = {0, 1}, blur = 3, color = alpha(0x0000004D, opacity)}
	}
	n := gui.node_open(ui, "dialog_btn", style, vis, key = u64(index + 1))
	gui.node_open(ui, "dialog_btn_label", {shrink = 0}, {
		text_color  = alpha(text_col, opacity),
		font_size   = 12,
		font_weight = weight,
	}, b.label)
	gui.node_close(ui)

	if has_kc {
		kc_style := gui.Style {
			min_width   = gui.px(KEYCAP_H),
			height      = gui.px(KEYCAP_H),
			padding     = {left = gui.px(6), right = gui.px(6)},
			align_items = .Center,
			justify     = .Center,
			shrink      = 0,
		}
		gui.node_open(ui, "dialog_btn_kc", kc_style, {bg = alpha(keycap_bg, opacity), radius = KEYCAP_H * 0.5})
		gui.node_open(ui, "dialog_btn_kc_text", {shrink = 0}, {text_color = alpha(keycap_txt, opacity), font_size = 10}, b.keycap)
		gui.node_close(ui)
		gui.node_close(ui)
	}

	r := gui.response(ui, n)
	node = n
	focused = .Focused in r
	if .Hovered in r || .Pressed in r do vis.bg = alpha(hover_bg, opacity)
	if .Focus_Visible in r {
		vis.border_color = alpha(theme.highlight_text, opacity)
		vis.border_width = 1
	}
	if focused {
		if gui.key_pressed(ui, n, keymap.K_ENTER) {
			clicked = true
			enter_pressed = true
		}
		if gui.key_pressed(ui, n, keymap.K_ESCAPE) do esc_pressed = true
		if gui.key_pressed(ui, n, keymap.K_SPACE) do space_pressed = true
		if gui.key_pressed(ui, n, keymap.K_DOWN) do nav_delta = 1
		else if gui.key_pressed(ui, n, keymap.K_UP) do nav_delta = -1
	}
	if .Clicked in r do clicked = true
	gui.node_set_visual(ui, n, vis)
	gui.node_close(ui)
	return
}

dialog :: proc(ui: ^gui.Ui, props: Dialog_Props, key: u64 = 0, loc := #caller_location) -> (res: Dialog_Result) {
	theme := theme_resolve(props.theme)
	opacity := clamp(props.opacity, 0, 1)

	backdrop_style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(0)},
		width    = gui.px(ui.width),
		height   = gui.px(ui.height),
	}
	backdrop_flags: gui.Node_Flags = {} if props.non_interactive else {.Hit, .Modal}
	root := gui.node_open(ui, "dialog", backdrop_style, {bg = alpha(theme.scrim_bg, opacity), flags = backdrop_flags}, key = key, loc = loc)
	defer gui.node_close(ui)
	if !props.non_interactive && .Clicked in gui.response(ui, root) do res.scrim_clicked = true

	st := gui.state(ui, root, Dialog_State)
	if st == nil do return

	pw := min(theme.width, max(f32(240), ui.width - 32))
	ch := card_height(props)
	has_bar := len(props.buttons) > 0
	total_h := ch + ((BAR_GAP + BAR_H) if has_bar else 0)
	px := math.floor((ui.width - pw) * 0.5)
	py := max(f32(48), math.floor((ui.height - total_h) * 0.5)) + props.offset_y

	// Outer vertical stack (card + floating pill action bar)
	stack_style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(px), top = gui.px(py)},
		width       = gui.px(pw),
		direction   = .Column,
		row_gap     = gui.px(BAR_GAP),
		align_items = .End,
	}
	gui.node_open(ui, "dialog_stack", stack_style, {})
	defer gui.node_close(ui)

	// 1. Upper card
	panel_flags: gui.Node_Flags = {.Hit, .Clip}
	if !has_bar do panel_flags += {.Focusable}
	panel_style := gui.Style {
		width     = gui.px(pw),
		padding   = {left = gui.px(PANEL_PAD), right = gui.px(PANEL_PAD), top = gui.px(PANEL_PAD), bottom = gui.px(PANEL_PAD)},
		direction = .Column,
		row_gap   = gui.px(SECTION_GAP),
		shrink    = 0,
	}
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
	if !props.non_interactive && !has_bar && !(.Focused in gui.response(ui, panel)) {
		gui.focus_set(ui, panel)
	}

	if gui.key_pressed(ui, root, keymap.K_ESCAPE) || gui.key_pressed(ui, panel, keymap.K_ESCAPE) do res.esc_pressed = true
	if gui.key_pressed(ui, root, keymap.K_ENTER) || gui.key_pressed(ui, panel, keymap.K_ENTER) do res.enter_pressed = true
	if gui.key_pressed(ui, root, keymap.K_SPACE) || gui.key_pressed(ui, panel, keymap.K_SPACE) do res.space_pressed = true
	if gui.key_pressed(ui, root, keymap.K_DOWN) || gui.key_pressed(ui, panel, keymap.K_DOWN) do res.nav_delta = 1
	else if gui.key_pressed(ui, root, keymap.K_UP) || gui.key_pressed(ui, panel, keymap.K_UP) do res.nav_delta = -1

	content_w := max(f32(0), pw - PANEL_PAD * 2)

	// Header block (title + body with 3px gap)
	if len(props.title) > 0 || len(props.body_text) > 0 {
		gui.node_open(ui, "dialog_hdr", {width = gui.px(content_w), direction = .Column, row_gap = gui.px(HEADER_GAP), shrink = 0}, {})
		if len(props.title) > 0 {
			gui.node_open(ui, "dialog_title", {width = gui.px(content_w), min_height = gui.px(TITLE_H), align_items = .Center, direction = .Row, shrink = 0}, {})
			gui.node_open(ui, "dialog_title_text", {shrink = 0}, {text_color = alpha(theme.title_color, opacity), font_size = 14, font_weight = .Semi_Bold}, props.title)
			gui.node_close(ui)
			gui.node_close(ui)
		}
		if len(props.body_text) > 0 {
			gui.node_open(ui, "dialog_body", {width = gui.px(content_w), min_height = gui.px(BODY_H), align_items = .Center, direction = .Row, shrink = 0}, {})
			gui.node_open(ui, "dialog_body_text", {shrink = 0}, {text_color = alpha(theme.body_color, opacity), font_size = 12}, props.body_text)
			gui.node_close(ui)
			gui.node_close(ui)
		}
		gui.node_close(ui)
	}

	// Optional highlight callout
	if len(props.highlight_text) > 0 {
		hl_style := gui.Style {
			width       = gui.px(content_w),
			height      = gui.px(HIGHLIGHT_H),
			padding     = {left = gui.px(10), right = gui.px(10)},
			direction   = .Row,
			align_items = .Center,
			shrink      = 0,
		}
		hl_vis := gui.Visual {
			bg            = alpha(theme.highlight_bg, opacity),
			top_highlight = alpha(theme.list_top_shade, opacity),
			bottom_shade  = alpha(theme.list_bottom_hl, opacity),
			border_color  = alpha(theme.list_border, opacity),
			border_width  = 1,
			radius        = 8,
		}
		gui.node_open(ui, "dialog_hl", hl_style, hl_vis)
		gui.node_open(ui, "dialog_hl_text", {shrink = 0}, {text_color = alpha(theme.highlight_text, opacity), font_size = 12, font_weight = .Medium}, props.highlight_text)
		gui.node_close(ui)
		gui.node_close(ui)
	}

	// Recessed rows list container (Base #1e1e2e, radius 10, padding 6px 10px)
	if len(props.rows) > 0 {
		list_inner_h := row_list_height(len(props.rows))
		total_rows_h := f32(len(props.rows)) * ROW_H
		max_scroll := max(f32(0), total_rows_h - list_inner_h)

		box_style := gui.Style {
			width     = gui.px(content_w),
			padding   = {left = gui.px(LIST_PAD_X), right = gui.px(LIST_PAD_X), top = gui.px(LIST_PAD_Y), bottom = gui.px(LIST_PAD_Y)},
			direction = .Column,
			shrink    = 0,
		}
		list_vis := gui.Visual {
			bg            = alpha(theme.list_bg, opacity),
			top_highlight = alpha(theme.list_top_shade, opacity),
			bottom_shade  = alpha(theme.list_bottom_hl, opacity),
			border_color  = alpha(theme.list_border, opacity),
			border_width  = 1,
			radius        = 10,
			flags         = {.Clip},
		}
		gui.node_open(ui, "dialog_list_box", box_style, list_vis)

		inner_w := max(f32(0), content_w - LIST_PAD_X * 2)
		vp_style := gui.Style {
			width     = gui.px(inner_w),
			height    = gui.px(list_inner_h),
			direction = .Column,
			overflow  = {.Hidden, .Hidden},
			shrink    = 0,
		}
		vp := gui.node_open(ui, "dialog_rows", vp_style, {flags = {.Clip}})
		st.scroll += gui.scroll_delta(ui, vp).y
		st.scroll = clamp(st.scroll, 0, max_scroll)

		content_style := gui.Style {
			direction = .Column,
			width     = gui.px(inner_w),
			height    = gui.px(total_rows_h),
			inset     = {top = gui.px(-st.scroll)},
			shrink    = 0,
		}
		gui.node_open(ui, "dialog_rows_content", content_style, {})

		first := 0
		last := len(props.rows)
		if total_rows_h > list_inner_h {
			first = clamp(int(math.floor(st.scroll / ROW_H)), 0, len(props.rows))
			last = clamp(int(math.ceil((st.scroll + list_inner_h) / ROW_H)) + 1, 0, len(props.rows))
		}
		if first > 0 {
			gui.node_open(ui, "dialog_rows_top_sp", {height = gui.px(f32(first) * ROW_H), width = gui.px(1), shrink = 0}, {})
			gui.node_close(ui)
		}

		for i in first ..< last {
			row := props.rows[i]
			row_bg := theme.row_selected_bg if row.selected else (theme.row_alt_bg if i % 2 == 1 else theme.row_bg)
			row_style := gui.Style {
				width       = gui.px(inner_w),
				height      = gui.px(ROW_H),
				padding     = {left = gui.px(4), right = gui.px(4)},
				direction   = .Row,
				align_items = .Center,
				column_gap  = gui.px(8),
				shrink      = 0,
			}
			row_vis := gui.Visual {
				bg     = alpha(row_bg, opacity) if row_bg != 0 else 0,
				radius = 6,
			}
			if props.rows_interactive && !row.has_toggle {
				row_vis.flags = {.Hit}
				row_vis.cursor = .Pointer
			}
			rn := gui.node_open(ui, "dialog_row", row_style, row_vis, key = u64(i + 1))
			if props.rows_interactive && !row.has_toggle {
				rr := gui.response(ui, rn)
				if !row.selected && .Hovered in rr {
					row_vis.bg = alpha(theme.row_hover_bg, opacity)
					gui.node_set_visual(ui, rn, row_vis)
				}
				if .Clicked in rr {
					res.row_clicked = true
					res.row_index = i
				}
			}

			// Optional round program icon
			if row.icon.key != 0 {
				gui.node_open(ui, "dialog_row_icon", {width = gui.px(ROW_ICON_SIZE), height = gui.px(ROW_ICON_SIZE), shrink = 0}, {image = row.icon, radius = ROW_ICON_SIZE / 2, opacity = opacity})
				gui.node_close(ui)
			}
			// Name
			gui.node_open(ui, "dialog_row_title", {shrink = 0}, {text_color = alpha(theme.row_text, opacity), font_size = 12, font_weight = .Medium}, row.title)
			gui.node_close(ui)

			// Meta (flex: 1)
			gui.node_open(ui, "dialog_row_sub_wrap", {grow = 1, min_width = gui.px(0), direction = .Row, align_items = .Center}, {flags = {.Clip}})
			if len(row.subtitle) > 0 {
				gui.node_open(ui, "dialog_row_sub", {shrink = 0}, {text_color = alpha(theme.row_sub_text, opacity), font_size = 11}, row.subtitle)
				gui.node_close(ui)
			}
			gui.node_close(ui)

			// Right side: segmented toggle (Keep | Kill) OR simple badge
			if row.has_toggle {
				on_lbl := row.toggle_on_label if len(row.toggle_on_label) > 0 else "Keep"
				off_lbl := row.toggle_off_label if len(row.toggle_off_label) > 0 else "Kill"
				track_style := gui.Style {
					height      = gui.px(SEG_H),
					padding     = {left = gui.px(2), right = gui.px(2), top = gui.px(2), bottom = gui.px(2)},
					direction   = .Row,
					align_items = .Center,
					column_gap  = gui.px(2),
					shrink      = 0,
				}
				seg_track_vis := gui.Visual {
					bg            = alpha(theme.seg_track_bg, opacity),
					top_highlight = alpha(0x00000059, opacity),
					bottom_shade  = alpha(0xFFFFFF14, opacity),
					border_color  = alpha(0x00000033, opacity),
					border_width  = 1,
					radius        = SEG_H * 0.5,
				}
				gui.node_open(ui, "dialog_seg", track_style, seg_track_vis)

				// Left segment (on / Keep)
				on_vis := gui.Visual {
					bg            = alpha(theme.seg_on_bg, opacity) if row.toggle_on else 0,
					top_highlight = alpha(0xFFFFFF29, opacity) if row.toggle_on else 0,
					bottom_shade  = alpha(0x0000004D, opacity) if row.toggle_on else 0,
					shadow        = {offset = {0, 1}, blur = 3, color = alpha(0x00000059, opacity)} if row.toggle_on else {},
					radius        = SEG_BTN_H * 0.5,
					cursor        = .Pointer,
					flags         = {.Hit},
				}
				on_n := gui.node_open(ui, "dialog_seg_on", {width = gui.px(SEG_BTN_W), height = gui.px(SEG_BTN_H), align_items = .Center, justify = .Center, shrink = 0}, on_vis)
				gui.node_open(ui, "dialog_seg_on_t", {shrink = 0}, {text_color = alpha(theme.seg_on_text if row.toggle_on else theme.seg_idle_text, opacity), font_size = 10, font_weight = .Semi_Bold}, on_lbl)
				gui.node_close(ui)
				if .Clicked in gui.response(ui, on_n) {
					res.row_clicked = true
					res.row_index = i
					res.row_toggle_set = true
					res.row_toggle_value = true
				}
				gui.node_close(ui)

				// Right segment (off / Kill)
				off_vis := gui.Visual {
					bg            = alpha(theme.seg_off_bg, opacity) if !row.toggle_on else 0,
					top_highlight = alpha(0xFFFFFF38, opacity) if !row.toggle_on else 0,
					bottom_shade  = alpha(0x0000004D, opacity) if !row.toggle_on else 0,
					shadow        = {offset = {0, 1}, blur = 3, color = alpha(0x00000059, opacity)} if !row.toggle_on else {},
					radius        = SEG_BTN_H * 0.5,
					cursor        = .Pointer,
					flags         = {.Hit},
				}
				off_n := gui.node_open(ui, "dialog_seg_off", {width = gui.px(SEG_BTN_W), height = gui.px(SEG_BTN_H), align_items = .Center, justify = .Center, shrink = 0}, off_vis)
				gui.node_open(ui, "dialog_seg_off_t", {shrink = 0}, {text_color = alpha(theme.seg_off_text if !row.toggle_on else theme.seg_idle_text, opacity), font_size = 10, font_weight = .Semi_Bold}, off_lbl)
				gui.node_close(ui)
				if .Clicked in gui.response(ui, off_n) {
					res.row_clicked = true
					res.row_index = i
					res.row_toggle_set = true
					res.row_toggle_value = false
				}
				gui.node_close(ui)

				gui.node_close(ui) // seg
			} else if len(row.badge) > 0 {
				bc := row.badge_color if row.badge_color != 0 else theme.highlight_text
				badge_style := gui.Style {
					height      = gui.px(SEG_BTN_H),
					padding     = {left = gui.px(7), right = gui.px(7)},
					align_items = .Center,
					justify     = .Center,
					shrink      = 0,
				}
				gui.node_open(ui, "dialog_row_badge", badge_style, {bg = alpha(theme.keycap_bg, opacity), radius = SEG_BTN_H * 0.5})
				gui.node_open(ui, "dialog_row_badge_text", {shrink = 0}, {text_color = alpha(bc, opacity), font_size = 10, font_weight = .Semi_Bold}, row.badge)
				gui.node_close(ui)
				gui.node_close(ui)
			}

			gui.node_close(ui) // row
		}

		if last < len(props.rows) {
			gui.node_open(ui, "dialog_rows_bot_sp", {height = gui.px(f32(len(props.rows) - last) * ROW_H), width = gui.px(1), shrink = 0}, {})
			gui.node_close(ui)
		}
		gui.node_close(ui) // content
		gui.node_close(ui) // vp
		gui.node_close(ui) // list_box
	}

	gui.node_close(ui) // panel

	// 2. Floating pill action bar (right-aligned below card)
	if has_bar {
		bar_style := gui.Style {
			height      = gui.px(BAR_H),
			padding     = {left = gui.px(3), right = gui.px(3)},
			direction   = .Row,
			align_items = .Center,
			column_gap  = gui.px(4),
			shrink      = 0,
		}
		bar_vis := gui.Visual {
			bg            = alpha(theme.bar_bg, opacity),
			top_highlight = alpha(theme.bar_top_highlight, opacity),
			bottom_shade  = alpha(theme.panel_bottom_shade, opacity),
			border_color  = alpha(theme.bar_border, opacity),
			border_width  = 1,
			radius        = BAR_H * 0.5,
			shadow        = {offset = theme.bar_shadow.offset, blur = theme.bar_shadow.blur, spread = theme.bar_shadow.spread, color = alpha(theme.bar_shadow.color, opacity)},
			flags         = {.Hit},
		}
		gui.node_open(ui, "dialog_bar", bar_style, bar_vis)

		default_idx := len(props.buttons) - 1
		for b, i in props.buttons {
			if b.kind == .Primary || b.kind == .Danger {
				default_idx = i
			}
		}
		default_node := gui.NONE
		any_btn_focused := false
		for b, i in props.buttons {
			btn_node, focused, clicked, enter_pressed, esc_pressed, space_pressed, nav_delta := dialog_pill_button(ui, b, i, theme, opacity)
			if i == default_idx do default_node = btn_node
			if focused do any_btn_focused = true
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
		// Keep focus trapped inside the modal dialog (even on reopen when another widget held focus).
		if !props.non_interactive && !any_btn_focused && default_node != gui.NONE {
			gui.focus_set(ui, default_node)
		}
		gui.node_close(ui) // bar
	}

	return
}
