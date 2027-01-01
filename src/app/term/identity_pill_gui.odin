package term

// Identity pill on packages/gui: the active tab's group badge and title in the top bar.
// Term-specific chrome (traffic-light clearance, groups, tab titles); all drawing and
// hit testing go through gui's node API.
//
// Values are logical pixels, matching the G2 geometric shadow and bevels.

import "../../../packages/gui"

// Design values (logical px).
PILL_H :: f32(34.0) // every pill of the top bar
TOP_BAR_NAME_FONT :: f32(13.0) // names in the top bar: groups, tabs, toast, popups
TOP_BAR_META_FONT :: f32(12.0) // status words, counts and hover hints in the top bar
TOP_BAR_HINT_H :: f32(24.0)
PILL_PAD_L :: f32(10.0) // fullscreen: before a title without a badge
PILL_PAD_L_BADGE :: f32(7.0) // fullscreen: before a badge
PILL_PAD_R :: f32(12.0)
PILL_GAP :: f32(10.0)
TITLE_MAX :: f32(320.0)
UNFOCUSED_OPACITY :: f32(0.6) // the pill's content and the popup chips while the window has no focus
TITLE_FONT_SIZE :: f32(12.0)
TITLE_LINE_H :: f32(18.0)
TITLE_HOVER_PAD_X :: f32(6.0)
TITLE_HOVER_PAD_Y :: f32(3.0)

DIVIDER_W :: f32(1.0)
DIVIDER_H :: f32(14.0)

BADGE_H :: f32(16.0)
BADGE_PAD_X :: f32(5.0)
BADGE_RADIUS :: f32(4.0)
BADGE_FONT_SIZE :: f32(9.0)
BADGE_NAME_MAX :: f32(120.0)
BADGE_NAME_BUF :: 128

// G2 colours and effects.
TOP_BAR_STRIP :: gui.Color(0x11111BFF) // Catppuccin Mocha crust (#11111b)
PILL_BG :: gui.Color(0x313244F0) // surface0, 0.94
PILL_SHADOW :: gui.Shadow{offset = {0, 4}, blur = 14, spread = 0, color = 0x00000066} // rgba(0,0,0,0.40)
PILL_TOP_HIGHLIGHT :: gui.Color(0xFFFFFF17) // rgba(255,255,255,0.09)
PILL_BOTTOM_SHADE :: gui.Color(0x00000059) // rgba(0,0,0,0.35)
PILL_BORDER :: gui.Color(0xFFFFFF0F) // rgba(255,255,255,0.06)
PILL_DIVIDER_COLOR :: gui.Color(0xFFFFFF1A) // rgba(255,255,255,0.10)
PILL_HOVER_BG :: gui.Color(0x45475A80) // surface1, 0.50
BADGE_HOVER_TINT :: gui.Color(0xFFFFFF2E) // rgba(255,255,255,0.18)
BADGE_HOVER_HALO :: gui.Shadow{offset = {0, 0}, blur = 0, spread = 2, color = 0x45475A99}
BADGE_TEXT_COLOR :: gui.Color(0x11111BFF) // crust
TITLE_TEXT_COLOR :: gui.Color(0xCDD6F4FF) // text

Gui_Pill_Part :: enum u8 {
	None,
	Group,
	Title,
}

Gui_Pill_Props :: struct {
	screen_w:          f32,
	bar_h:             f32,
	offset_y:          f32, // fullscreen slide-in offset (≤ 0)
	alpha:             f32,
	interactive:       bool,
	is_fullscreen:     bool,
	traffic_clearance: f32, // x where the native traffic lights end (windowed only)
	window_margin:     f32,
	title:             string,
	group_name:        string, // "" = the tab has no group
	group_color:       gui.Color,
	hovered:           Gui_Pill_Part,
	max_title_w:       f32, // <= 0: TITLE_MAX
	dimmed:            bool, // the window has no focus: badge and title fade, the pill does not
}

// All rects are absolute logical pixels.
Gui_Pill_Geometry :: struct {
	visible:         bool,
	interactive:     bool,
	bar_rect:        gui.Layout_Rect,
	pill_rect:       gui.Layout_Rect,
	divider_rect:    gui.Layout_Rect, // empty in fullscreen
	badge_rect:      gui.Layout_Rect,
	title_text_rect: gui.Layout_Rect,
	title_rect:      gui.Layout_Rect, // padded hit/hover rect around the title only
	badge_buf:       [BADGE_NAME_BUF]u8,
	badge_len:       int,
	has_badge:       bool,
}

gui_pill_rgba_f32 :: proc "contextless" (c: [4]f32) -> gui.Color {
	channel :: proc "contextless" (v: f32) -> u8 { return u8(clamp(v, 0, 1) * 255 + 0.5) }
	return gui.rgba(channel(c[0]), channel(c[1]), channel(c[2]), channel(c[3]))
}

@(private = "file")
_uppercase_into :: proc "contextless" (dst: []u8, src: string) -> string {
	n := min(len(src), len(dst))
	if n < len(src) {
		for n > 0 && (src[n] & 0xC0) == 0x80 {
			n -= 1
		}
	}
	for i in 0 ..< n {
		c := src[i]
		dst[i] = c - ('a' - 'A') if (c >= 'a' && c <= 'z') else c
	}
	return string(dst[:n])
}

@(private = "file")
_tint_white :: proc "contextless" (c: gui.Color, amount: f32) -> gui.Color {
	a := clamp(amount, 0, 1)
	r := f32(c >> 24 & 0xFF)
	g := f32(c >> 16 & 0xFF)
	b := f32(c >> 8 & 0xFF)
	channel :: proc "contextless" (v, t: f32) -> u8 { return u8(clamp(v + (255 - v) * t, 0, 255) + 0.5) }
	return gui.rgba(channel(r, a), channel(g, a), channel(b, a), u8(c & 0xFF))
}

@(private = "file")
_rect_contains :: proc "contextless" (r: gui.Layout_Rect, x, y: f32) -> bool {
	return r.w > 0 && r.h > 0 && x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

gui_pill_contains :: proc "contextless" (geom: ^Gui_Pill_Geometry, x, y: f32) -> bool {
	if geom == nil || !geom.visible || !geom.interactive do return false
	return _rect_contains(geom.pill_rect, x, y)
}

// gui_pill_part_at names the interactive part under (x, y) in logical pixels.
gui_pill_part_at :: proc "contextless" (geom: ^Gui_Pill_Geometry, x, y: f32) -> Gui_Pill_Part {
	if !gui_pill_contains(geom, x, y) do return .None
	if geom.has_badge && _rect_contains(geom.badge_rect, x, y) do return .Group
	if _rect_contains(geom.title_rect, x, y) do return .Title
	return .None
}

// gui_pill_geometry resolves the pill's rects without allocating.
gui_pill_geometry :: proc(ui: ^gui.Ui, props: Gui_Pill_Props) -> (res: Gui_Pill_Geometry) {
	if props.alpha <= 0.001 || props.bar_h <= 0 || props.screen_w <= 0 do return res

	margin := max(f32(8.0), props.window_margin)
	pill_h := min(PILL_H, props.bar_h)
	pill_y := (props.bar_h - pill_h) * 0.5 + props.offset_y
	res.bar_rect = {0, props.offset_y, props.screen_w, props.bar_h}

	gap := PILL_GAP
	divider_w := DIVIDER_W
	lead_w := PILL_PAD_L_BADGE if len(props.group_name) > 0 else PILL_PAD_L
	if !props.is_fullscreen {
		lead_w = max(f32(0), props.traffic_clearance - margin) + 2 * gap + divider_w
		res.divider_rect = {margin + lead_w - gap - divider_w, pill_y + (pill_h - DIVIDER_H) * 0.5, divider_w, DIVIDER_H}
	}

	measure_w :: proc(ui: ^gui.Ui, text: string, size: f32) -> f32 {
		if ui != nil do return gui.measure_text(ui, text, size).x
		return f32(len(text)) * size * 0.6
	}
	title := props.title if len(props.title) > 0 else "Shell"
	title_max := min(props.max_title_w, TITLE_MAX) if props.max_title_w > 0 else TITLE_MAX
	title_w := min(measure_w(ui, title, TITLE_FONT_SIZE), title_max)

	res.has_badge = len(props.group_name) > 0
	badge_w: f32 = 0
	badge_name_w: f32 = 0
	if res.has_badge {
		upper := _uppercase_into(res.badge_buf[:], props.group_name)
		res.badge_len = len(upper)
		badge_name_w = min(measure_w(ui, upper, BADGE_FONT_SIZE), BADGE_NAME_MAX)
		badge_w = 2 * BADGE_PAD_X + badge_name_w
	}
	content_w := title_w + ((badge_w + gap) if res.has_badge else 0)
	max_w := max(f32(0), props.screen_w - 2 * margin)
	pill_w := min(lead_w + content_w + PILL_PAD_R, max_w)
	res.pill_rect = {margin, pill_y, pill_w, pill_h}

	x := res.pill_rect.x + lead_w
	if res.has_badge {
		res.badge_rect = {x, pill_y + (pill_h - BADGE_H) * 0.5, badge_w, BADGE_H}
		x += badge_w + gap
	}
	res.title_text_rect = {x, pill_y + (pill_h - TITLE_LINE_H) * 0.5, title_w, TITLE_LINE_H}
	hx := max(res.pill_rect.x + 3.0, x - TITLE_HOVER_PAD_X)
	hr := min(res.pill_rect.x + pill_w - 3.0, x + title_w + TITLE_HOVER_PAD_X)
	hy := res.pill_rect.y + TITLE_HOVER_PAD_Y
	res.title_rect = {hx, hy, max(f32(0), hr - hx), pill_h - 2 * TITLE_HOVER_PAD_Y}
	res.visible = true
	res.interactive = props.interactive
	return res
}

@(private = "file")
_local_rect :: proc "contextless" (r, origin: gui.Layout_Rect) -> gui.Layout_Rect {
	return {r.x - origin.x, r.y - origin.y, r.w, r.h}
}

@(private = "file")
_abs_style :: proc "contextless" (r: gui.Layout_Rect) -> gui.Style {
	return {
		position = .Absolute,
		inset    = {left = gui.px(r.x), top = gui.px(r.y)},
		width    = gui.px(r.w),
		height   = gui.px(r.h),
	}
}

// gui_pill_build draws the pill and returns its geometry for host pointer routing.
gui_pill_build :: proc(ui: ^gui.Ui, props: Gui_Pill_Props) -> (res: Gui_Pill_Geometry) {
	res = gui_pill_geometry(ui, props)
	if !res.visible do return res

	p := term_palette()
	pill_style := _abs_style(res.pill_rect)
	pill_vis := gui.Visual {
		bg            = term_color(p.surface_pill),
		top_highlight = term_color(p.top_highlight),
		bottom_shade  = term_color(p.bottom_shade),
		border_color  = term_color(p.border),
		border_width  = 1,
		radius        = res.pill_rect.h * 0.5,
		shadow        = term_shadow(p.shadow_md),
		cursor        = .Pointer,
		flags         = {.Hit, .Clip},
		opacity       = clamp(props.alpha, f32(0), f32(1)), // gui carries it down to the children
	}
	gui.node_open(ui, "identity_pill", pill_style, pill_vis, key = 0x4944_4C4C)
	defer gui.node_close(ui)
	content_opacity := UNFOCUSED_OPACITY if props.dimmed else f32(1)

	if !props.is_fullscreen && res.divider_rect.w > 0 {
		dr := _local_rect(res.divider_rect, res.pill_rect)
		gui.node_open(ui, "identity_divider", _abs_style(dr), {bg = term_color(p.divider)})
		gui.node_close(ui)
	}

	if res.has_badge {
		br := _local_rect(res.badge_rect, res.pill_rect)
		style := _abs_style(br)
		style.align_items = .Center
		style.padding.left = gui.px(BADGE_PAD_X) // not centred: a name over BADGE_NAME_MAX keeps its start
		vis := gui.Visual {
			bg      = props.group_color,
			radius  = BADGE_RADIUS,
			cursor  = .Pointer,
			flags   = {.Hit, .Clip},
			opacity = content_opacity,
		}
		if props.hovered == .Group {
			vis.bg = _tint_white(props.group_color, 0.18)
			vis.shadow = term_shadow(p.badge_hover_halo)
		}
		gui.node_open(ui, "identity_badge", style, vis, key = 0x4944_4247)
		gui.node_open(ui, "identity_badge_text", {}, {
			text_color  = term_color(p.text_on_accent),
			font_size   = BADGE_FONT_SIZE,
			font_weight = .Bold,
		}, string(res.badge_buf[:res.badge_len]))
		gui.node_close(ui)
		gui.node_close(ui)
	}

	tr := _local_rect(res.title_rect, res.pill_rect)
	style := _abs_style(tr)
	style.align_items = .Center
	style.padding.left = gui.px(res.title_text_rect.x - res.title_rect.x) // a title over TITLE_MAX keeps its start
	vis := gui.Visual {
		bg      = term_color(p.pill_hover) if props.hovered == .Title else 0,
		radius  = tr.h * 0.5,
		cursor  = .Pointer,
		flags   = {.Hit, .Clip},
		opacity = content_opacity,
	}
	title := props.title if len(props.title) > 0 else "Shell"
	gui.node_open(ui, "identity_title", style, vis, key = 0x4944_5454)
	gui.node_open(ui, "identity_title_text", {}, {
		text_color  = term_color(p.text),
		font_size   = TITLE_FONT_SIZE,
		font_weight = .Semi_Bold,
	}, title)
	gui.node_close(ui)
	gui.node_close(ui)
	return res
}
