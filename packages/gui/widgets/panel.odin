package gui_widgets

// Generic floating panel frame (optional backdrop scrim, tactile surface with
// Gaussian shadow and inner bevel, and optional header bar with title).
//
// Zero Term concepts; no steady-state heap allocations.

import gui ".."

Panel_Theme :: struct {
	scrim_bg:      gui.Color,
	bg:            gui.Color,
	border:        gui.Color,
	top_highlight: gui.Color,
	bottom_shade:  gui.Color,
	shadow:        gui.Shadow,
	title_color:   gui.Color,
	radius:        f32,
	header_height: f32,
	title_size:    f32,
	outline:       gui.Color, // 1px line just outside the frame
}

PANEL_THEME_DEFAULT :: Panel_Theme {
	scrim_bg      = 0x11111B9E, // Catppuccin Mocha crust, 62%
	bg            = 0x1E1E2EFF, // base
	border        = 0xFFFFFF14, // rgba(255,255,255,0.08)
	top_highlight = 0xFFFFFF1A, // rgba(255,255,255,0.10)
	bottom_shade  = 0x00000000, // none
	shadow        = {offset = {0, 20}, blur = 56, spread = 0, color = 0x00000099},
	title_color   = 0xCDD6F4FF, // text
	radius        = 10,
	header_height = 32,
	title_size    = 13,
	outline       = 0x00000080, // rgba(0,0,0,0.5)
}

@(private = "file")
PANEL_OUTLINE_WIDTH :: f32(1)

Panel_Props :: struct {
	content_rect: gui.Layout_Rect, // inner content area; header sits above it
	title:        string,
	modal:        bool, // draws backdrop scrim across the window
	opacity:      f32,  // 0 treated as 1
	theme:        Panel_Theme,
}

@(private = "file")
panel_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	clamped := clamp(a, 0, 1)
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(clamp(base * clamped, 0, 1) * 255 + 0.5))
}

@(private = "file")
panel_theme_resolve :: proc(t: Panel_Theme) -> Panel_Theme {
	t := t
	z := Panel_Theme{}
	def := PANEL_THEME_DEFAULT
	if t.scrim_bg == z.scrim_bg do t.scrim_bg = def.scrim_bg
	if t.bg == z.bg do t.bg = def.bg
	if t.border == z.border do t.border = def.border
	if t.top_highlight == z.top_highlight do t.top_highlight = def.top_highlight
	if t.bottom_shade == z.bottom_shade do t.bottom_shade = def.bottom_shade
	if t.shadow.color == z.shadow.color && t.shadow.blur == 0 && t.shadow.offset == {} && t.shadow.spread == 0 {
		t.shadow = def.shadow
	}
	if t.title_color == z.title_color do t.title_color = def.title_color
	if t.radius == 0 do t.radius = def.radius
	if t.header_height == 0 do t.header_height = def.header_height
	if t.title_size == 0 do t.title_size = def.title_size
	if t.outline == z.outline do t.outline = def.outline
	return t
}

panel :: proc(ui: ^gui.Ui, props: Panel_Props, key: u64 = 0, loc := #caller_location) -> (frame_rect, header_rect: gui.Layout_Rect, shown: bool) {
	if ui == nil || props.content_rect.w <= 0 || props.content_rect.h <= 0 do return {}, {}, false
	theme := panel_theme_resolve(props.theme)
	opacity := clamp(props.opacity if props.opacity > 0 else f32(1), 0, 1)

	hdr_h := theme.header_height if len(props.title) > 0 else f32(0)
	frame_rect = {
		x = props.content_rect.x,
		y = props.content_rect.y - hdr_h,
		w = props.content_rect.w,
		h = props.content_rect.h + hdr_h,
	}
	if hdr_h > 0 {
		header_rect = {frame_rect.x, frame_rect.y, frame_rect.w, hdr_h}
	}

	if props.modal {
		scrim_style := gui.Style {
			position = .Absolute,
			inset    = {left = gui.px(0), top = gui.px(0)},
			width    = gui.px(ui.width),
			height   = gui.px(ui.height),
		}
		gui.node_open(ui, "panel_scrim", scrim_style, {bg = panel_alpha(theme.scrim_bg, opacity)}, key = key, loc = loc)
		gui.node_close(ui)
	}

	frame_style := gui.Style {
		position  = .Absolute,
		inset     = {left = gui.px(frame_rect.x), top = gui.px(frame_rect.y)},
		width     = gui.px(frame_rect.w),
		height    = gui.px(frame_rect.h),
		direction = .Column,
	}
	frame_vis := gui.Visual {
		bg            = panel_alpha(theme.bg, opacity),
		top_highlight = panel_alpha(theme.top_highlight, opacity),
		bottom_shade  = panel_alpha(theme.bottom_shade, opacity),
		border_color  = panel_alpha(theme.border, opacity),
		border_width  = 1,
		radius        = theme.radius,
		shadow        = {offset = theme.shadow.offset, blur = theme.shadow.blur, spread = theme.shadow.spread, color = panel_alpha(theme.shadow.color, opacity)},
	}
	gui.node_open(ui, "panel", frame_style, frame_vis, key = key, loc = loc)
	defer gui.node_close(ui)

	// A node has one shadow and the frame's is the drop shadow, so the outline
	// is the unblurred shadow of an empty node over the frame.
	outline_style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(0)},
		width    = gui.px(frame_rect.w),
		height   = gui.px(frame_rect.h),
	}
	gui.node_open(ui, "panel_outline", outline_style, {
		radius = theme.radius,
		shadow = {spread = PANEL_OUTLINE_WIDTH, color = panel_alpha(theme.outline, opacity)},
	})
	gui.node_close(ui)

	if hdr_h > 0 {
		hdr_style := gui.Style {
			width       = gui.px(frame_rect.w),
			height      = gui.px(hdr_h),
			padding     = {left = gui.px(14), right = gui.px(14)},
			direction   = .Row,
			align_items = .Center,
			shrink      = 0,
		}
		gui.node_open(ui, "panel_header", hdr_style, {})
		gui.node_open(ui, "panel_header_text", {}, {
			text_color  = panel_alpha(theme.title_color, opacity),
			font_size   = theme.title_size,
			font_weight = .Semi_Bold,
		}, props.title)
		gui.node_close(ui)
		gui.node_close(ui)
	}

	return frame_rect, header_rect, true
}
