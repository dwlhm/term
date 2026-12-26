package gui_widgets

// Generic floating notice banner (status dot + single-line message) anchored
// to the top-right corner of a caller-supplied bounds rect.
//
// Zero Term concepts; no steady-state heap allocations.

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
	bg            = 0x1E1E2EEB, // Catppuccin Mocha base, 92%
	highlight_bg  = 0x2A3248F2, // subtle accent surface
	border        = 0x45475ACC, // surface1
	top_highlight = 0xFFFFFF1A,
	bottom_shade  = 0x0000004D,
	shadow        = {offset = {0, 4}, blur = 12, spread = 0, color = 0x00000066},
	text_color    = 0xCDD6F4FF, // text
	dot_color     = 0x89B4FAFF, // blue
	radius        = 8,
	height        = 24,
	font_size     = 11,
}

Banner_Props :: struct {
	bounds:    gui.Layout_Rect,
	text:      string,
	dot_color: gui.Color, // 0 = theme.dot_color
	highlight: bool,
	opacity:   f32, // 0 treated as 1
	theme:     Banner_Theme,
}

@(private = "file")
banner_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	a := clamp(a, 0, 1)
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(clamp(base * a, 0, 1) * 255))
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

banner :: proc(ui: ^gui.Ui, props: Banner_Props, key: u64 = 0, loc := #caller_location) -> (box: gui.Layout_Rect, shown: bool) {
	if ui == nil || len(props.text) == 0 || props.bounds.w <= 56 do return {}, false
	theme := banner_theme_resolve(props.theme)
	opacity := clamp(props.opacity if props.opacity > 0 else f32(1), 0, 1)

	text_w := gui.measure_text(ui, props.text, theme.font_size).x
	w := min(text_w + 34, props.bounds.w - 16)
	if w <= 40 do return {}, false

	h := theme.height
	x := props.bounds.x + props.bounds.w - w - 8
	y := props.bounds.y + 8
	box = {x, y, w, h}

	bg := theme.highlight_bg if props.highlight else theme.bg
	dot := props.dot_color if props.dot_color != 0 else theme.dot_color

	style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(x), top = gui.px(y)},
		width       = gui.px(w),
		height      = gui.px(h),
		padding     = {left = gui.px(10), right = gui.px(10)},
		direction   = .Row,
		align_items = .Center,
		column_gap  = gui.px(6),
	}
	vis := gui.Visual {
		bg            = banner_alpha(bg, opacity),
		top_highlight = banner_alpha(theme.top_highlight, opacity),
		bottom_shade  = banner_alpha(theme.bottom_shade, opacity),
		border_color  = banner_alpha(theme.border, opacity),
		border_width  = 1,
		radius        = theme.radius,
		shadow        = {offset = theme.shadow.offset, blur = theme.shadow.blur, spread = theme.shadow.spread, color = banner_alpha(theme.shadow.color, opacity)},
		flags         = {.Clip},
	}
	gui.node_open(ui, "banner", style, vis, key = key, loc = loc)
	defer gui.node_close(ui)

	gui.node_open(ui, "banner_dot", {width = gui.px(6), height = gui.px(6), shrink = 0}, {bg = banner_alpha(dot, opacity), radius = 3})
	gui.node_close(ui)

	lbl_w := max(f32(0), w - 32)
	gui.node_open(ui, "banner_text", {width = gui.px(lbl_w), height = gui.px(h), align_items = .Center, shrink = 0}, {text_color = banner_alpha(theme.text_color, opacity), font_size = theme.font_size}, props.text)
	gui.node_close(ui)

	return box, true
}
