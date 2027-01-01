package gui_widgets

// Attention toast: a one-line pill that says which thing wants attention and
// why, with a button to go there and a "+N" button for the ones still waiting.
//
//	res := w.toast(ui, {x = 8, y = 8, title = "build", context_label = "in WEB",
//		status = "failed", accent_color = RED, more_count = waiting - 1})
//	if res.action_clicked do open(...)
//	if res.more_clicked do show_waiting(...)
//
// Contract notes:
//   - The caller owns what is shown and for how long: clicks are only reported,
//     and the toast stays until the caller stops building it.
//   - x and y are from the top left of its parent. Its width follows its text,
//     up to max_width and the right edge of the window; past that first the
//     context is cut off, then the title.
//   - Without its button (hide_action) the whole toast is the button: a click
//     anywhere but on "+N" is action_clicked.
//   - It takes the pointer, so clicks do not reach what is below it, but never
//     the keyboard focus: it may appear while the user is typing.

import "core:strconv"
import gui ".."

Toast_Theme :: struct {
	bg:               gui.Color,
	top_highlight:    gui.Color,
	bottom_shade:     gui.Color,
	shadow:           gui.Shadow,
	accent:           gui.Color, // when props name no accent_color
	rim:              gui.Color, // when props name no rim_color
	title_text:       gui.Color,
	context_text:     gui.Color,
	button_text:      gui.Color,
	button_bg:        gui.Color,
	button_hover_bg:  gui.Color,
	divider:          gui.Color,
	more_bg:          gui.Color,
	more_hover_bg:    gui.Color,

	height:           f32, // <= 0 uses the default, like the font sizes
	radius:           f32,
	font_size:        f32,
	button_font_size: f32,
	more_font_size:   f32,
	title_gap:        f32, // title to context
}

TOAST_THEME_DEFAULT :: Toast_Theme {
	bg               = 0x313244F5, // Catppuccin Mocha surface0, 0.96
	top_highlight    = 0xFFFFFF17, // 0.09
	bottom_shade     = 0x00000059, // 0.35
	shadow           = {offset = {0, 6}, blur = 18, color = 0x00000073}, // 0.45
	accent           = 0xF9E2AFFF, // yellow
	rim              = 0xFFFFFF0F, // 0.06
	title_text       = 0xCDD6F4FF, // text
	context_text     = 0xA6ADC8FF, // subtext0
	button_text      = 0xCDD6F4FF,
	button_bg        = 0xFFFFFF14, // 0.08
	button_hover_bg  = 0xFFFFFF29, // 0.16
	divider          = 0xFFFFFF1A, // 0.10
	more_bg          = 0x45475AFF, // surface1
	more_hover_bg    = 0x585B70FF, // surface2
	height           = 30,
	radius           = 15,
	font_size        = 12,
	button_font_size = 11,
	more_font_size   = 10,
	title_gap        = 4, // about a space
}

TOAST_ACTION_DEFAULT :: "Open"

@(private = "file")
TOAST_PAD_LEFT :: f32(12)
@(private = "file")
TOAST_PAD_RIGHT :: f32(6) // after a button
@(private = "file")
TOAST_GAP :: f32(8)
@(private = "file")
TOAST_CONTEXT_SHRINK :: f32(1000) // against the title's 1: the context gives way first
@(private = "file")
TOAST_WINDOW_MARGIN :: f32(8)
@(private = "file")
TOAST_DOT :: f32(8)
@(private = "file")
TOAST_ICON_SIZE :: f32(16)
@(private = "file")
TOAST_RIM_W :: f32(1)
@(private = "file")
TOAST_BUTTON_H :: f32(20)
@(private = "file")
TOAST_ACTION_PAD_X :: f32(8)
@(private = "file")
TOAST_MORE_PAD_X :: f32(7)
@(private = "file")
TOAST_MORE_MIN_W :: f32(22)
@(private = "file")
TOAST_DIVIDER :: [2]f32{1, 14}
@(private = "file")
TOAST_MORE_BYTES :: 24 // "+" and the 19 digits of max(int)

Toast_Props :: struct {
	x, y:          f32,
	title:         string, // empty: no toast
	context_label: string, // muted, after the title; may be empty
	status:        string, // in accent_color; may be empty
	accent_color:  gui.Color, // 0 = theme.accent
	rim_color:     gui.Color, // 0 = theme.rim
	action_label:  string, // empty = TOAST_ACTION_DEFAULT
	hide_action:     bool, // no button: the whole toast takes the click
	icon:            gui.Image_Ref, // key != 0 draws an icon instead of dot/leading_icon
	icon_letter:     Letter_Tile, // drawn instead without an icon
	leading_icon:    string, // a glyph in title_text instead of the dot
	no_dot:          bool, // neither dot nor its gap; leading_icon still shows
	max_width:       f32, // <= 0: only the window's edge limits it
	more_count:      int, // <= 0 leaves out the divider and "+N"
	opacity:         f32, // 0 treated as 1: to hide the toast, do not build it
	offset:          [2]f32, // post-layout transform offset (no relayout)
	non_interactive: bool, // true while fading out: clicks pass through
	theme:           Toast_Theme, // zero = TOAST_THEME_DEFAULT
}

Toast_Result :: struct {
	action_clicked: bool,
	more_clicked:   bool,
	// Where the toast is on screen, from the previous frame: zero in the first
	// one, which asks for another.
	rect:           gui.Layout_Rect,
}

@(private = "file")
toast_theme_resolve :: proc "contextless" (theme: Toast_Theme) -> Toast_Theme {
	def := TOAST_THEME_DEFAULT
	if theme == {} do return def
	out := theme
	if out.height <= 0 do out.height = def.height
	if out.font_size <= 0 do out.font_size = def.font_size
	if out.button_font_size <= 0 do out.button_font_size = def.button_font_size
	if out.more_font_size <= 0 do out.more_font_size = def.more_font_size
	if out.title_gap <= 0 do out.title_gap = def.title_gap
	return out
}

@(private = "file")
toast_action_label :: proc "contextless" (props: ^Toast_Props) -> string {
	return props.action_label if len(props.action_label) > 0 else TOAST_ACTION_DEFAULT
}

@(private = "file")
toast_pad_right :: proc "contextless" (props: ^Toast_Props) -> f32 {
	return TOAST_PAD_LEFT if props.hide_action && props.more_count <= 0 else TOAST_PAD_RIGHT
}

@(private = "file")
toast_more_text :: proc(buf: ^[TOAST_MORE_BYTES]u8, count: int) -> string {
	buf[0] = '+'
	digits := strconv.write_int(buf[1:], i64(count), 10)
	return string(buf[:1 + len(digits)])
}

// toast_measure_width is the width the toast takes when nothing cuts it off:
// neither max_width nor the window's edge counts. 0 for a toast without a title.
toast_measure_width :: proc(ui: ^gui.Ui, props: Toast_Props) -> f32 {
	if ui == nil || len(props.title) == 0 do return 0
	props := props
	theme := toast_theme_resolve(props.theme)
	width := TOAST_PAD_LEFT + toast_pad_right(&props)
	if has_icon_or_letter(props.icon, props.icon_letter) {
		width += TOAST_ICON_SIZE + TOAST_GAP
	} else if len(props.leading_icon) > 0 {
		width += gui.measure_text(ui, props.leading_icon, theme.font_size).x + TOAST_GAP
	} else if !props.no_dot {
		width += TOAST_DOT + TOAST_GAP
	}
	width += gui.measure_text(ui, props.title, theme.font_size).x
	if len(props.context_label) > 0 do width += theme.title_gap + gui.measure_text(ui, props.context_label, theme.font_size).x
	if len(props.status) > 0 do width += TOAST_GAP + gui.measure_text(ui, props.status, theme.font_size).x
	if !props.hide_action {
		width += TOAST_GAP + 2 * TOAST_ACTION_PAD_X + gui.measure_text(ui, toast_action_label(&props), theme.button_font_size).x
	}
	if props.more_count > 0 {
		buf: [TOAST_MORE_BYTES]u8
		text_w := gui.measure_text(ui, toast_more_text(&buf, props.more_count), theme.more_font_size).x
		width += TOAST_GAP + TOAST_DIVIDER.x + TOAST_GAP + max(text_w + 2 * TOAST_MORE_PAD_X, TOAST_MORE_MIN_W)
	}
	return width
}

@(private = "file")
Toast_Button :: struct {
	label:        string,
	bg, hover_bg: gui.Color,
	text:         gui.Color,
	font_size:    f32,
	weight:       gui.Font_Weight,
	pad_x, min_w: f32,
}

@(private = "file")
toast_button :: proc(ui: ^gui.Ui, b: Toast_Button, interactive := true, loc := #caller_location) -> (clicked: bool) {
	style := gui.Style {
		height      = gui.px(TOAST_BUTTON_H),
		min_width   = gui.px(b.min_w) if b.min_w > 0 else {},
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
		padding     = {left = gui.px(b.pad_x), right = gui.px(b.pad_x)},
	}
	n := gui.node_open(ui, "toast_button", style, {}, loc = loc)
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	gui.node_set_visual(ui, n, {
		bg     = b.hover_bg if (interactive && .Hovered in r) else b.bg,
		radius = TOAST_BUTTON_H / 2,
		cursor = .Pointer if interactive else .Default,
		flags  = {.Hit} if interactive else {},
	})
	label(ui, b.label, b.text, b.font_size, b.weight)
	return interactive && .Clicked in r
}

toast :: proc(ui: ^gui.Ui, props: Toast_Props, key: u64 = 0, loc := #caller_location) -> (res: Toast_Result) {
	if ui == nil || len(props.title) == 0 do return
	props := props
	theme := toast_theme_resolve(props.theme)
	accent := props.accent_color if props.accent_color != 0 else theme.accent
	max_width := max(ui.width - props.x - TOAST_WINDOW_MARGIN, 0)
	if props.max_width > 0 do max_width = min(max_width, props.max_width)

	style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(props.x), top = gui.px(props.y)},
		height      = gui.px(theme.height),
		max_width   = gui.px(max_width),
		padding     = {left = gui.px(TOAST_PAD_LEFT), right = gui.px(toast_pad_right(&props))},
		align_items = .Center,
		column_gap  = gui.px(TOAST_GAP),
	}
	interactive := !props.non_interactive
	visual := gui.Visual {
		bg            = theme.bg,
		top_highlight = theme.top_highlight,
		bottom_shade  = theme.bottom_shade,
		border_color  = props.rim_color if props.rim_color != 0 else theme.rim,
		border_width  = TOAST_RIM_W,
		radius        = theme.radius,
		shadow        = theme.shadow,
		opacity       = min(props.opacity, 1) if props.opacity > 0 else f32(1),
		offset        = props.offset,
		cursor        = .Pointer if interactive && props.hide_action else .Default,
		flags        = {.Hit, .Reads_Size} if interactive else {.Reads_Size},
	}
	root := gui.node_open(ui, "toast", style, visual, key = key, loc = loc)
	defer gui.node_close(ui)
	res.rect, _ = gui.node_rect(ui, root)

	if has_icon_or_letter(props.icon, props.icon_letter) {
		icon_or_letter(ui, props.icon, props.icon_letter, TOAST_ICON_SIZE)
	} else if len(props.leading_icon) > 0 {
		label(ui, props.leading_icon, theme.title_text, theme.font_size)
	} else if !props.no_dot {
		if box(ui, {width = gui.px(TOAST_DOT), height = gui.px(TOAST_DOT), shrink = 0}, {bg = accent, radius = TOAST_DOT / 2}) {}
	}

	if box(ui, {min_width = gui.px(0), align_items = .Center, column_gap = gui.px(theme.title_gap)}) {
		clipped_text(ui, props.title, theme.title_text, theme.font_size, .Semi_Bold, {})
		clipped_text(ui, props.context_label, theme.context_text, theme.font_size, .Regular, {shrink = TOAST_CONTEXT_SHRINK})
	}
	if len(props.status) > 0 do label(ui, props.status, accent, theme.font_size, .Semi_Bold)

	if props.hide_action {
		// "+N" is hit before the toast around it, so its click does not come here.
		res.action_clicked = interactive && .Clicked in gui.response(ui, root)
	} else {
		res.action_clicked = toast_button(ui, {
			label     = toast_action_label(&props),
			bg        = theme.button_bg,
			hover_bg  = theme.button_hover_bg,
			text      = theme.button_text,
			font_size = theme.button_font_size,
			pad_x     = TOAST_ACTION_PAD_X,
		}, interactive)
	}

	if props.more_count > 0 {
		if box(ui, {width = gui.px(TOAST_DIVIDER.x), height = gui.px(TOAST_DIVIDER.y), shrink = 0}, {bg = theme.divider}) {}
		buf: [TOAST_MORE_BYTES]u8 // node_open copies the text
		res.more_clicked = toast_button(ui, {
			label     = toast_more_text(&buf, props.more_count),
			bg        = theme.more_bg,
			hover_bg  = theme.more_hover_bg,
			text      = theme.button_text,
			font_size = theme.more_font_size,
			weight    = .Bold,
			pad_x     = TOAST_MORE_PAD_X,
			min_w     = TOAST_MORE_MIN_W,
		}, interactive)
	}
	return
}
