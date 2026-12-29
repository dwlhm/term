package gui_widgets

// Generic floating panel: a card around content the host draws itself, an
// action pill above the card's top right corner, a resize handle in the card's
// bottom right corner, an optional scrim behind them and an optional progress
// bar along the card's top edge.
//
//	res := w.panel(ui, {content_rect = rect, modal = true, title = "logs", status = "failed"}, key = id)
//	if res.dragged do move(id, res.drag_delta)
//	if res.resized do resize(id, res.resize_delta)
//	if res.minimize_clicked || res.scrim_clicked do minimize(id)
//	if res.close_clicked do close(id)
//
// Contract notes:
//   - The pill sits outside the card, so it never covers the content. Leave
//     PANEL_PILL_RISE pixels free above content_rect for it.
//   - The card is a Host_Input node: the pointer over it is the host's, except
//     on the resize handle (PANEL_RESIZE_HANDLE pixels square).
//   - The host decides what a resize does: the panel only reports the way of
//     the pointer, and knows no smallest or largest size. With no_resize there
//     is no handle: the corner is the host's, like the rest of the card.
//   - Build overlapping panels back to front.
//   - It never takes the keyboard focus.
//
// Zero Term concepts; no steady-state heap allocations.

import "core:time"
import gui ".."

Panel_Theme :: struct {
	scrim_bg:           gui.Color,
	bg:                 gui.Color,
	border:             gui.Color,
	top_highlight:      gui.Color,
	bottom_shade:       gui.Color,
	shadow:             gui.Shadow,
	radius:             f32,
	outline:            gui.Color, // 1px line just outside the card

	pill_bg:            gui.Color,
	pill_border:        gui.Color,
	pill_top_highlight: gui.Color,
	pill_bottom_shade:  gui.Color,
	pill_shadow:        gui.Shadow,
	grip:               gui.Color,
	button_bg:          gui.Color,
	button_hover_bg:    gui.Color,
	button_icon:        gui.Color,
	title_text:         gui.Color,
	status_text:       gui.Color, // when Panel_Props.status_color is 0
}

PANEL_THEME_DEFAULT :: Panel_Theme {
	scrim_bg           = 0x11111B9E, // Catppuccin Mocha crust, 62%
	bg                 = 0x1E1E2EFF, // base
	border             = 0xFFFFFF14, // rgba(255,255,255,0.08)
	top_highlight      = 0xFFFFFF1A, // rgba(255,255,255,0.10)
	bottom_shade       = 0x00000000, // none
	shadow             = {offset = {0, 20}, blur = 56, spread = 0, color = 0x00000099},
	radius             = 10,
	outline            = 0x00000080, // rgba(0,0,0,0.5)
	pill_bg            = 0x313244FF, // surface0
	pill_border        = 0xFFFFFF0F, // rgba(255,255,255,0.06)
	pill_top_highlight = 0xFFFFFF14, // rgba(255,255,255,0.08)
	pill_bottom_shade  = 0x00000059, // rgba(0,0,0,0.35)
	pill_shadow        = {offset = {0, 2}, blur = 8, spread = 0, color = 0x00000066},
	grip               = 0x7F849CFF, // overlay1
	button_bg          = 0x45475AFF, // surface1
	button_hover_bg    = 0x585B70FF, // surface2
	button_icon        = 0xCDD6F4FF, // text
	title_text         = 0xCDD6F4FF, // text
	status_text        = 0xA6ADC8FF, // subtext0
}

// How far the pill's top edge is above the card's (2px gap so the header feels attached).
PANEL_PILL_RISE :: f32(30)

// The side of the square in the card's bottom right corner that resizes it.
PANEL_RESIZE_HANDLE :: f32(16)

@(private = "file")
PANEL_OUTLINE_WIDTH :: f32(1)

@(private = "file")
PILL_HEIGHT :: f32(28)
@(private = "file")
PILL_PAD_LEFT :: f32(10)
@(private = "file")
PILL_PAD_RIGHT :: f32(3)
@(private = "file")
PILL_GAP :: f32(4)
@(private = "file")
PILL_BUTTON :: f32(22)
@(private = "file")
PILL_ICON_FONT :: f32(14)
@(private = "file")
PILL_STATUS_FONT :: f32(11)
@(private = "file")
PILL_TITLE_FONT :: f32(11)
@(private = "file")
PILL_TITLE_MAX :: f32(160)
@(private = "file")
PILL_TITLE_MIN :: f32(24) // a longer title with less room than this is left out
@(private = "file")
GRIP_COLUMNS :: 2
@(private = "file")
GRIP_ROWS :: 3
@(private = "file")
GRIP_DOT :: f32(2)
@(private = "file")
GRIP_GAP :: f32(2)
@(private = "file")
GRIP_WIDTH :: f32(GRIP_COLUMNS) * GRIP_DOT + f32(GRIP_COLUMNS - 1) * GRIP_GAP
@(private = "file")
GRIP_HEIGHT :: f32(GRIP_ROWS) * GRIP_DOT + f32(GRIP_ROWS - 1) * GRIP_GAP
@(private = "file")
GRIP_SPACE :: f32(4) // between the grip and what follows, besides the gap

// The dots of the resize handle's cue: a triangle that fills the corner.
@(private = "file")
RESIZE_DOTS :: 3 // along each side
@(private = "file")
RESIZE_DOT_INSET :: f32(4) // from the card's edges, inside its rounded corner

@(private = "file")
PANEL_PROGRESS_HEIGHT :: f32(2)
@(private = "file")
PANEL_PROGRESS_COLOR :: gui.Color(0x89B4FAFF) // Catppuccin Mocha blue
@(private = "file")
PANEL_SLIDE_WIDTH :: f32(0.3) // of the panel's width
@(private = "file")
PANEL_SLIDE_PERIOD :: 1600 * time.Millisecond
@(private = "file")
PANEL_SLIDE_FRAME :: 16 * time.Millisecond

// Panel_Progress_Mode is what the bar along the panel's top edge shows.
Panel_Progress_Mode :: enum u8 {
	None, // no bar
	Determinate, // filled from the left up to Panel_Props.progress
	Indeterminate, // a short bar that slides across, over and over
}

Panel_Props :: struct {
	content_rect:   gui.Layout_Rect, // the card
	modal:          bool, // draws the scrim, which keeps the pointer from what is behind
	scrim_rect:     gui.Layout_Rect, // without a size: the whole window
	opacity:        f32, // 0 treated as 1
	no_resize:      bool, // leaves the resize handle out
	hide_pill:      bool, // leaves the header pill out (e.g. when occluded by a front panel)
	theme:          Panel_Theme,
	title:         string, // on the pill, right of the grip; may be empty; cut off or left out on a narrow card
	status:         string, // on the pill, left of the buttons; may be empty
	status_color:   gui.Color, // 0 = theme.status_text
	progress_mode:  Panel_Progress_Mode,
	progress:       f32, // Determinate only: 0..1, clamped; NaN counts as 0
	progress_color: gui.Color, // 0 = blue
}

Panel_Result :: struct {
	close_clicked:    bool,
	minimize_clicked: bool,
	maximize_toggled: bool, // double-click on the header pill (outside buttons)
	scrim_clicked:    bool,
	dragged:          bool, // the pill is held, from the press on; false on its buttons
	drag_delta:       [2]f32, // how far the pointer went since the last frame, in pixels
	resized:          bool, // the resize handle is held, from the press on
	resize_delta:     [2]f32, // like drag_delta
}

@(private = "file")
Panel_Drag :: struct {
	held: bool,
	last: [2]f32,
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
panel_shadow :: proc "contextless" (s: gui.Shadow, a: f32) -> gui.Shadow {
	s := s
	s.color = panel_alpha(s.color, a)
	return s
}

@(private = "file")
panel_theme_resolve :: proc(t: Panel_Theme) -> Panel_Theme {
	t := t
	def := PANEL_THEME_DEFAULT
	if t.scrim_bg == 0 do t.scrim_bg = def.scrim_bg
	if t.bg == 0 do t.bg = def.bg
	if t.border == 0 do t.border = def.border
	if t.top_highlight == 0 do t.top_highlight = def.top_highlight
	if t.bottom_shade == 0 do t.bottom_shade = def.bottom_shade
	if t.shadow == {} do t.shadow = def.shadow
	if t.radius == 0 do t.radius = def.radius
	if t.outline == 0 do t.outline = def.outline
	if t.pill_bg == 0 do t.pill_bg = def.pill_bg
	if t.pill_border == 0 do t.pill_border = def.pill_border
	if t.pill_top_highlight == 0 do t.pill_top_highlight = def.pill_top_highlight
	if t.pill_bottom_shade == 0 do t.pill_bottom_shade = def.pill_bottom_shade
	if t.pill_shadow == {} do t.pill_shadow = def.pill_shadow
	if t.grip == 0 do t.grip = def.grip
	if t.button_bg == 0 do t.button_bg = def.button_bg
	if t.button_hover_bg == 0 do t.button_hover_bg = def.button_hover_bg
	if t.button_icon == 0 do t.button_icon = def.button_icon
	if t.title_text == 0 do t.title_text = def.title_text
	if t.status_text == 0 do t.status_text = def.status_text
	return t
}

@(private = "file")
panel_shown :: proc "contextless" (props: ^Panel_Props) -> bool {
	return props.content_rect.w > 0 && props.content_rect.h > 0
}

// panel_pill_widths returns the width of the pill and of the title on it: 0
// without a title or without room for one. cut: the title is longer than that.
@(private = "file")
panel_pill_widths :: proc(ui: ^gui.Ui, props: ^Panel_Props) -> (pill, title: f32, cut: bool) {
	pill = PILL_PAD_LEFT + GRIP_WIDTH + GRIP_SPACE + 2 * (PILL_GAP + PILL_BUTTON) + PILL_PAD_RIGHT
	if len(props.status) > 0 do pill += PILL_GAP + gui.measure_text(ui, props.status, PILL_STATUS_FONT).x
	if len(props.title) == 0 do return
	// The title never makes the pill wider than the card.
	whole := gui.measure_text(ui, props.title, PILL_TITLE_FONT).x
	room := min(PILL_TITLE_MAX, props.content_rect.w - pill - PILL_GAP)
	if whole <= 0 || room < min(whole, PILL_TITLE_MIN) do return
	title = min(whole, room)
	return pill + PILL_GAP + title, title, whole > room
}

// panel_pill_rect is where panel puts the pill of props: a host that draws the
// content above the gui needs it to leave the pill visible. Without a size when
// the panel is not shown.
panel_pill_rect :: proc(ui: ^gui.Ui, props: Panel_Props) -> gui.Layout_Rect {
	props := props
	if ui == nil || !panel_shown(&props) do return {}
	width, _, _ := panel_pill_widths(ui, &props)
	card := props.content_rect
	// A card narrower than the pill can be at the left edge: the pill stays whole.
	return {max(0, card.x + card.w - width), card.y - PANEL_PILL_RISE, width, PILL_HEIGHT}
}

// edge_progress draws the bar along the top edge of rect, a box in the open node
// with rounded corners. progress is as in Panel_Props; color 0 = blue.
edge_progress :: proc(
	ui: ^gui.Ui,
	rect: gui.Layout_Rect,
	radius: f32,
	mode: Panel_Progress_Mode,
	progress: f32,
	color: gui.Color,
	opacity: f32 = 1,
	key: u64 = 0,
	loc := #caller_location,
) {
	w := rect.w
	bar_w, bar_x: f32
	switch mode {
	case .None:
		return
	case .Determinate:
		if !(progress > 0) do return // NaN too
		bar_w = min(progress, 1) * w
	case .Indeterminate:
		now := gui.frame_time(ui)
		gui.request_wake(ui, now + PANEL_SLIDE_FRAME)
		p := f32(now %% PANEL_SLIDE_PERIOD) / f32(PANEL_SLIDE_PERIOD)
		eased := p * p * (3 - 2 * p) // smoothstep, close to CSS ease-in-out
		bar_w = PANEL_SLIDE_WIDTH * w
		bar_x = eased * (w + bar_w) - bar_w // from just off the left edge to just off the right
	}

	// The clip has the box's full size, so that its rounded corners cut the
	// bar. It is a node of its own: clipping a panel would cut its outline.
	gui.node_open(ui, "edge_progress_clip", panel_at(rect), {radius = radius, flags = {.Clip}}, key = key, loc = loc)
	bar_color := color if color != 0 else PANEL_PROGRESS_COLOR
	gui.node_open(ui, "edge_progress", panel_at({0, 0, bar_w, PANEL_PROGRESS_HEIGHT}), {bg = panel_alpha(bar_color, opacity), offset = {bar_x, 0}})
	gui.node_close(ui)
	gui.node_close(ui)
}

@(private)
panel_at :: proc "contextless" (r: gui.Layout_Rect) -> gui.Style {
	return {
		position = .Absolute,
		inset    = {left = gui.px(r.x), top = gui.px(r.y)},
		width    = gui.px(r.w),
		height   = gui.px(r.h),
	}
}

@(private = "file")
panel_button :: proc(ui: ^gui.Ui, icon: string, theme: ^Panel_Theme, opacity: f32, loc := #caller_location) -> (clicked: bool) {
	style := gui.Style {
		width       = gui.px(PILL_BUTTON),
		height      = gui.px(PILL_BUTTON),
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
	}
	n := gui.node_open(ui, "panel_button", style, {}, loc = loc)
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	gui.node_set_visual(ui, n, {
		bg     = panel_alpha(theme.button_hover_bg if .Hovered in r else theme.button_bg, opacity),
		radius = PILL_BUTTON / 2,
		cursor = .Pointer,
		flags  = {.Hit},
	})
	label(ui, icon, panel_alpha(theme.button_icon, opacity), PILL_ICON_FONT)
	return .Clicked in r
}

@(private = "file")
panel_grip :: proc(ui: ^gui.Ui, color: gui.Color) {
	style := gui.Style {
		width  = gui.px(GRIP_WIDTH),
		height = gui.px(GRIP_HEIGHT),
		margin = {right = gui.px(GRIP_SPACE)},
		shrink = 0,
	}
	if box(ui, style) {
		for i in 0 ..< GRIP_COLUMNS * GRIP_ROWS {
			at := gui.Layout_Rect {
				x = f32(i % GRIP_COLUMNS) * (GRIP_DOT + GRIP_GAP),
				y = f32(i / GRIP_COLUMNS) * (GRIP_DOT + GRIP_GAP),
				w = GRIP_DOT,
				h = GRIP_DOT,
			}
			if box(ui, panel_at(at), {bg = color, radius = GRIP_DOT / 2}, key = u64(i)) {}
		}
	}
}

// panel_drag follows the pointer while n, the pill or the resize handle, is
// held. The node moves along with what the host does with the delta, so only
// the pointer's place counts.
@(private = "file")
panel_drag :: proc(ui: ^gui.Ui, n: u32) -> (dragged: bool, delta: [2]f32) {
	st := gui.state(ui, n, Panel_Drag)
	if st == nil do return
	// The frame of the release still has the way since the frame before it.
	held := gui.node_active(ui, n)
	if !held && !(st.held && ui.mouse_released) {
		st.held = false
		return
	}
	pos := gui.mouse_pos(ui)
	delta = pos - (st.last if st.held else ui.press_pos)
	st.held, st.last = held, pos
	return true, delta
}

// panel_resize is the handle in the card's bottom right corner. It shows its
// dots only while the pointer is on it or holds it.
@(private = "file")
panel_resize :: proc(ui: ^gui.Ui, card: gui.Layout_Rect, theme: ^Panel_Theme, opacity: f32, res: ^Panel_Result) {
	w, h := min(PANEL_RESIZE_HANDLE, card.w), min(PANEL_RESIZE_HANDLE, card.h)
	at := gui.Layout_Rect{card.x + card.w - w, card.y + card.h - h, w, h}
	n := gui.node_open(ui, "panel_resize", panel_at(at), {cursor = .Pointer, flags = {.Hit}})
	defer gui.node_close(ui)
	res.resized, res.resize_delta = panel_drag(ui, n)
	if !res.resized && .Hovered not_in gui.response(ui, n) do return

	color := panel_alpha(theme.grip, opacity)
	for row in 0 ..< RESIZE_DOTS {
		for column in 0 ..< RESIZE_DOTS - row {
			// Counted from the corner.
			dot := gui.Layout_Rect {
				x = w - RESIZE_DOT_INSET - GRIP_DOT - f32(column) * (GRIP_DOT + GRIP_GAP),
				y = h - RESIZE_DOT_INSET - GRIP_DOT - f32(row) * (GRIP_DOT + GRIP_GAP),
				w = GRIP_DOT,
				h = GRIP_DOT,
			}
			if box(ui, panel_at(dot), {bg = color, radius = GRIP_DOT / 2}, key = u64(row * RESIZE_DOTS + column)) {}
		}
	}
}

@(private = "file")
panel_pill :: proc(ui: ^gui.Ui, props: ^Panel_Props, theme: ^Panel_Theme, opacity: f32, res: ^Panel_Result) {
	style := panel_at(panel_pill_rect(ui, props^))
	style.align_items = .Center
	style.column_gap = gui.px(PILL_GAP)
	style.padding = {left = gui.px(PILL_PAD_LEFT), right = gui.px(PILL_PAD_RIGHT)}
	visual := gui.Visual {
		bg            = panel_alpha(theme.pill_bg, opacity),
		top_highlight = panel_alpha(theme.pill_top_highlight, opacity),
		bottom_shade  = panel_alpha(theme.pill_bottom_shade, opacity),
		border_color  = panel_alpha(theme.pill_border, opacity),
		border_width  = 1,
		radius        = PILL_HEIGHT / 2,
		shadow        = panel_shadow(theme.pill_shadow, opacity),
		flags         = {.Hit},
	}
	n := gui.node_open(ui, "panel_pill", style, visual)
	defer gui.node_close(ui)
	pill_r := gui.response(ui, n)
	res.dragged, res.drag_delta = panel_drag(ui, n)

	panel_grip(ui, panel_alpha(theme.grip, opacity))
	if _, title_w, cut := panel_pill_widths(ui, props); title_w > 0 {
		// It takes no input of its own, so holding it holds the pill. Only a title
		// that is cut gets a clip: gui measures text as Regular, and the clip would
		// shave the slightly wider Semi_Bold of one that fits.
		title_visual := gui.Visual{flags = {.Clip} if cut else {}}
		if box(ui, {width = gui.px(title_w), shrink = 0}, title_visual) {
			label(ui, props.title, panel_alpha(theme.title_text, opacity), PILL_TITLE_FONT, .Semi_Bold)
		}
	}
	if len(props.status) > 0 {
		color := props.status_color if props.status_color != 0 else theme.status_text
		label(ui, props.status, panel_alpha(color, opacity), PILL_STATUS_FONT, .Semi_Bold)
	}
	res.minimize_clicked = panel_button(ui, "−", theme, opacity)
	res.close_clicked = panel_button(ui, "×", theme, opacity)
	if .Pressed in pill_r && gui.mouse_clicks(ui) >= 2 && !res.minimize_clicked && !res.close_clicked {
		res.maximize_toggled = true
	}
}

panel :: proc(ui: ^gui.Ui, props: Panel_Props, key: u64 = 0, loc := #caller_location) -> (res: Panel_Result) {
	props := props
	if ui == nil || !panel_shown(&props) do return
	theme := panel_theme_resolve(props.theme)
	opacity := min(props.opacity, 1) if props.opacity > 0 else f32(1)

	// Without a size: it only gives the parts below ids of their own.
	gui.node_open(ui, "panel_root", panel_at({}), {}, key = key, loc = loc)
	defer gui.node_close(ui)

	if props.modal {
		window := props.scrim_rect.w <= 0 || props.scrim_rect.h <= 0
		scrim := gui.Layout_Rect{0, 0, ui.width, ui.height} if window else props.scrim_rect
		n := gui.node_open(ui, "panel_scrim", panel_at(scrim), {
			bg     = panel_alpha(theme.scrim_bg, opacity),
			radius = 0 if window else theme.radius,
			flags  = {.Hit},
		})
		res.scrim_clicked = .Clicked in gui.response(ui, n)
		gui.node_close(ui)
	}

	card := props.content_rect
	frame_vis := gui.Visual {
		bg            = panel_alpha(theme.bg, opacity),
		top_highlight = panel_alpha(theme.top_highlight, opacity),
		bottom_shade  = panel_alpha(theme.bottom_shade, opacity),
		border_color  = panel_alpha(theme.border, opacity),
		border_width  = 1,
		radius        = theme.radius,
		shadow        = panel_shadow(theme.shadow, opacity),
		flags         = {.Host_Input},
	}
	gui.node_open(ui, "panel", panel_at(card), frame_vis)
	// A node has one shadow and the card's is the drop shadow, so the outline
	// is the unblurred shadow of an empty node over the card.
	gui.node_open(ui, "panel_outline", panel_at({0, 0, card.w, card.h}), {
		radius = theme.radius,
		shadow = {spread = PANEL_OUTLINE_WIDTH, color = panel_alpha(theme.outline, opacity)},
	})
	gui.node_close(ui)
	edge_progress(ui, {0, 0, card.w, card.h}, theme.radius, props.progress_mode, props.progress, props.progress_color, opacity)
	gui.node_close(ui)

	if !props.no_resize do panel_resize(ui, card, &theme, opacity, &res) // above the card, which leaves the pointer to the host
	if !props.hide_pill do panel_pill(ui, &props, &theme, opacity, &res)
	return res
}
