package gui_widgets

// Generic floating notice banner (status dot + single-line message) anchored
// to a corner of a caller-supplied bounds rect.
//
// Zero Term concepts; no steady-state heap allocations.

import "core:math"
import gui ".."

Banner_Theme :: struct {
	bg:            gui.Color,
	highlight_bg:  gui.Color,
	border:        gui.Color,
	top_highlight: gui.Color,
	bottom_shade:  gui.Color,
	shadow:        gui.Shadow,
	text_color:    gui.Color,
	dot_color:     gui.Color,
	radius:        f32,
	height:        f32,
	font_size:     f32,
}

BANNER_THEME_DEFAULT :: Banner_Theme {
	bg            = 0x313244FF, // Catppuccin Mocha surface0
	highlight_bg  = 0x313244FF, // the same surface: the dot tells the states apart
	border        = 0xFFFFFF0F, // 0.06
	top_highlight = 0xFFFFFF14, // 0.08
	bottom_shade  = 0x00000000, // none
	shadow        = {offset = {0, 2}, blur = 8, spread = 0, color = 0x00000066}, // 0.40
	text_color    = 0xCDD6F4FF, // text
	dot_color     = 0xCBA6F7FF, // mauve
	radius        = 14,
	height        = 28,
	font_size     = 11,
}

@(private = "file")
BANNER_MARGIN :: f32(8) // from the edges of bounds
@(private = "file")
BANNER_PAD_X :: f32(12)
@(private = "file")
BANNER_DOT :: f32(7)
@(private = "file")
BANNER_GAP :: f32(6) // dot to text

Banner_Props :: struct {
	bounds:    gui.Layout_Rect,
	corner:    Corner,
	lift:      f32, // extra room between it and the top or bottom edge, for what is stacked there
	text:      string,
	dot_color: gui.Color, // 0 = theme.dot_color
	highlight: bool,
	clickable: bool, // pointer cursor + hover tint; click reported via clicked out-param
	opacity:   f32, // 0 treated as 1
	theme:     Banner_Theme,
}

@(private = "file")
banner_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	clamped := clamp(a, 0, 1)
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(clamp(base * clamped, 0, 1) * 255 + 0.5))
}

@(private = "file")
banner_theme_resolve :: proc(t: Banner_Theme) -> Banner_Theme {
	t := t
	z := Banner_Theme{}
	def := BANNER_THEME_DEFAULT
	if t.bg == z.bg do t.bg = def.bg
	if t.highlight_bg == z.highlight_bg do t.highlight_bg = def.highlight_bg
	if t.border == z.border do t.border = def.border
	if t.top_highlight == z.top_highlight do t.top_highlight = def.top_highlight
	if t.bottom_shade == z.bottom_shade do t.bottom_shade = def.bottom_shade
	if t.shadow.color == z.shadow.color && t.shadow.blur == 0 && t.shadow.offset == {} && t.shadow.spread == 0 {
		t.shadow = def.shadow
	}
	if t.text_color == z.text_color do t.text_color = def.text_color
	if t.dot_color == z.dot_color do t.dot_color = def.dot_color
	if t.radius == 0 do t.radius = def.radius
	if t.height == 0 do t.height = def.height
	if t.font_size == 0 do t.font_size = def.font_size
	return t
}

banner :: proc(ui: ^gui.Ui, props: Banner_Props, key: u64 = 0, clicked: ^bool = nil, loc := #caller_location) -> (box: gui.Layout_Rect, shown: bool) {
	if ui == nil || len(props.text) == 0 || props.bounds.w <= 56 do return {}, false
	theme := banner_theme_resolve(props.theme)
	opacity := clamp(props.opacity if props.opacity > 0 else f32(1), 0, 1)

	chrome_w := 2 * BANNER_PAD_X + BANNER_DOT + BANNER_GAP
	text_w := math.ceil(gui.measure_text(ui, props.text, theme.font_size).x)
	w := min(text_w + chrome_w, props.bounds.w - 2 * BANNER_MARGIN)
	if w <= 40 do return {}, false

	box = corner_rect(props.bounds, {w, theme.height}, props.corner, BANNER_MARGIN, props.lift)

	bg := theme.highlight_bg if props.highlight else theme.bg
	dot := props.dot_color if props.dot_color != 0 else theme.dot_color

	style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(box.x), top = gui.px(box.y)},
		width       = gui.px(w),
		height      = gui.px(theme.height),
		padding     = {left = gui.px(BANNER_PAD_X), right = gui.px(BANNER_PAD_X)},
		direction   = .Row,
		align_items = .Center,
		column_gap  = gui.px(BANNER_GAP),
	}
	vis := gui.Visual {
		bg            = banner_alpha(bg, opacity),
		top_highlight = banner_alpha(theme.top_highlight, opacity),
		bottom_shade  = banner_alpha(theme.bottom_shade, opacity),
		border_color  = banner_alpha(theme.border, opacity),
		border_width  = 1,
		radius        = theme.radius,
		shadow        = {offset = theme.shadow.offset, blur = theme.shadow.blur, spread = theme.shadow.spread, color = banner_alpha(theme.shadow.color, opacity)},
		cursor        = .Pointer if props.clickable else .Default,
		flags         = {.Hit} if props.clickable else {},
	}
	n := gui.node_open(ui, "banner", style, vis, key = key, loc = loc)
	defer gui.node_close(ui)
	if props.clickable {
		r := gui.response(ui, n)
		if .Hovered in r {
			vis.border_color = banner_alpha(dot, opacity)
			gui.node_set_visual(ui, n, vis)
		}
		if clicked != nil && .Clicked in r do clicked^ = true
	}

	gui.node_open(ui, "banner_dot", {width = gui.px(BANNER_DOT), height = gui.px(BANNER_DOT), shrink = 0}, {bg = banner_alpha(dot, opacity), radius = BANNER_DOT / 2})
	gui.node_close(ui)

	// Cut at the padding: text that ran on would meet the round end of the pill.
	clipped_text(ui, props.text, banner_alpha(theme.text_color, opacity), theme.font_size, .Regular, {width = gui.px(w - chrome_w), shrink = 0})

	return box, true
}
