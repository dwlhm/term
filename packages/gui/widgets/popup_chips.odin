package gui_widgets

// Popup chips: one pill per popup in a row that ends at right_x. When there
// are more than POPUP_CHIPS_MAX_ROW popups or the row is wider than max_width,
// one pill takes its place: a stack of the first avatars and a "+N" badge for
// the rest.
//
//	res := w.popup_chips(ui, {right_x = width - 8, y = 8, max_width = room, chips = chips})
//	if res.clicked do toggle(res.clicked_id)
//	if res.overflow_clicked do show_all()
//
// Contract notes:
//   - The caller orders the chips: chips[0] is the leftmost one, and the stack
//     shows the first POPUP_CHIPS_MAX_AVATARS, so put the latest used first.
//   - Chip ids must be unique in the slice; gui reports a repeated one.
//   - right_x and y are from the top left of the parent; y is the top edge.
//   - The stack shows fewer avatars when max_width asks for it. Its badge is
//     always shown when a chip has no avatar there, even if that alone is wider
//     than max_width: the popups stay reachable.
//   - It takes the pointer, but never the keyboard focus.

import "core:strconv"
import gui ".."

Popup_Chip :: struct {
	id:           u64,
	icon:         gui.Image_Ref, // key != 0 draws a round icon instead of the letter avatar
	letter:       string, // in the avatar; may be empty
	label:        string, // may be empty
	avatar_color: gui.Color,
	open:         bool, // draws the theme's open_border around the chip
	running:      bool, // draws a small ring after the label
	status:       string, // after the label; may be empty
	status_color: gui.Color, // status and running ring; 0 = theme.label_text and theme.running
}

Popup_Chips_Theme :: struct {
	bg:                gui.Color,
	top_highlight:     gui.Color,
	bottom_shade:      gui.Color,
	border:            gui.Color,
	stack_border:      gui.Color,
	open_border:       gui.Color,
	shadow:            gui.Shadow,
	avatar_text:       gui.Color,
	avatar_ring:       gui.Color, // parts the overlapping avatars of the stack
	label_text:        gui.Color,
	running:           gui.Color,
	more_bg:           gui.Color,
	more_hover_bg:     gui.Color,

	border_width:      f32,
	open_border_width: f32,
	height:            f32, // <= 0 uses the default, like the font sizes
	radius:            f32,
	gap:               f32,
	chip_overlap:      f32, // > 0 pulls adjacent row chips together using negative left margin
	stack_overlap:     f32, // <= 0 uses STACK_OVERLAP (2 px)
	font_size:         f32,
	avatar_font_size:  f32, // avatars and the "+N" badge
}

POPUP_CHIPS_THEME_DEFAULT :: Popup_Chips_Theme {
	bg                = 0x313244F0, // Catppuccin Mocha surface0, 0.94
	top_highlight     = 0xFFFFFF17, // 0.09
	bottom_shade      = 0x00000059, // 0.35
	border            = 0xFFFFFF0F, // 0.06
	stack_border      = 0xFFFFFF14, // 0.08
	open_border       = 0x89B4FAFF, // blue
	shadow            = {offset = {0, 4}, blur = 14, color = 0x00000066}, // 0.4
	avatar_text       = 0x11111BFF, // crust
	avatar_ring       = 0x313244FF, // surface0
	label_text        = 0xCDD6F4FF, // text
	running           = 0x89B4FAFF, // blue
	more_bg           = 0x45475AFF, // surface1
	more_hover_bg     = 0x585B70FF, // surface2
	border_width      = 1,
	open_border_width = 1.5,
	height            = 30,
	radius            = 15,
	gap               = 8,
	font_size         = 11,
	avatar_font_size  = 10,
}

POPUP_CHIPS_MAX_AVATARS :: 5
// More than this many popups always collapse into the avatar stack, even when
// max_width would fit individual pills.
POPUP_CHIPS_MAX_ROW :: 5

@(private = "file")
CHIP_PAD_LEFT :: f32(5)
@(private = "file")
CHIP_PAD_RIGHT :: f32(11)
@(private = "file")
CHIP_GAP :: f32(7)
@(private = "file")
CHIP_AVATAR :: f32(20)
@(private = "file")
CHIP_RUNNING :: f32(10)
@(private = "file")
CHIP_RUNNING_W :: f32(1.6)
@(private = "file")
STACK_PAD_X :: f32(4)
@(private = "file")
STACK_AVATAR :: f32(22)
@(private = "file")
STACK_OVERLAP :: f32(2)
@(private = "file")
STACK_RING_W :: f32(2)
@(private = "file")
STACK_MORE_PAD_X :: f32(7)
@(private = "file")
STACK_MORE_BYTES :: 24 // "+" and the 19 digits of max(int)

Popup_Chips_Props :: struct {
	right_x:   f32, // right edge of the row
	y:         f32,
	max_width: f32,
	chips:     []Popup_Chip, // empty: nothing is drawn
	opacity:   f32, // 0 treated as 1: to hide the chips, do not build them
	theme:     Popup_Chips_Theme, // zero = POPUP_CHIPS_THEME_DEFAULT
}

Popup_Chips_Result :: struct {
	clicked:          bool, // a chip was clicked: clicked_id
	clicked_id:       u64,
	overflow_clicked: bool, // the stack was clicked, on an avatar or on "+N"
}

@(private = "file")
popup_chips_theme_resolve :: proc "contextless" (theme: Popup_Chips_Theme) -> Popup_Chips_Theme {
	def := POPUP_CHIPS_THEME_DEFAULT
	if theme == {} do return def
	out := theme
	if out.height <= 0 do out.height = def.height
	if out.stack_overlap <= 0 do out.stack_overlap = STACK_OVERLAP
	if out.font_size <= 0 do out.font_size = def.font_size
	if out.avatar_font_size <= 0 do out.avatar_font_size = def.avatar_font_size
	return out
}

@(private = "file")
_stack_overlap :: proc "contextless" (theme: ^Popup_Chips_Theme) -> f32 {
	return theme.stack_overlap if theme.stack_overlap > 0 else STACK_OVERLAP
}

// chip_width is the width that layout gives the chip.
@(private = "file")
chip_width :: proc(ui: ^gui.Ui, c: ^Popup_Chip, theme: ^Popup_Chips_Theme) -> f32 {
	width := CHIP_PAD_LEFT + CHIP_AVATAR + CHIP_PAD_RIGHT
	if len(c.label) > 0 do width += CHIP_GAP + gui.measure_text(ui, c.label, theme.font_size).x
	if c.running do width += CHIP_GAP + CHIP_RUNNING
	if len(c.status) > 0 do width += CHIP_GAP + gui.measure_text(ui, c.status, theme.font_size).x
	return width
}

// chips_fit stops at the first chip past max_width, so a long list costs no
// more than a full row.
@(private = "file")
chips_fit :: proc(ui: ^gui.Ui, props: ^Popup_Chips_Props, theme: ^Popup_Chips_Theme) -> bool {
	if len(props.chips) > POPUP_CHIPS_MAX_ROW do return false
	total: f32
	for &c, i in props.chips {
		if i > 0 do total += theme.gap - theme.chip_overlap
		total += chip_width(ui, &c, theme)
		if total > props.max_width do return false
	}
	return true
}

@(private = "file")
more_text :: proc(buf: ^[STACK_MORE_BYTES]u8, count: int) -> string {
	buf[0] = '+'
	digits := strconv.write_int(buf[1:], i64(count), 10)
	return string(buf[:1 + len(digits)])
}

// stack_width is the width of the stack with shown > 0 avatars of count popups.
@(private = "file")
stack_width :: proc(ui: ^gui.Ui, count, shown: int, theme: ^Popup_Chips_Theme) -> f32 {
	ov := _stack_overlap(theme)
	width := 2 * STACK_PAD_X + f32(shown) * (STACK_AVATAR - ov) + ov
	if count > shown {
		buf: [STACK_MORE_BYTES]u8
		text_w := gui.measure_text(ui, more_text(&buf, count - shown), theme.avatar_font_size).x
		width += max(text_w + 2 * STACK_MORE_PAD_X, STACK_AVATAR) - ov
	}
	return width
}

// popup_chips_stack_width is the room the row needs once its chips are a stack:
// with every avatar the stack shows by itself. 0 without popups.
popup_chips_stack_width :: proc(ui: ^gui.Ui, count: int, theme: Popup_Chips_Theme = {}) -> f32 {
	if ui == nil || count <= 0 do return 0
	resolved := popup_chips_theme_resolve(theme)
	return stack_width(ui, count, min(count, POPUP_CHIPS_MAX_AVATARS), &resolved)
}

// stack_avatar_count is how many avatars fit max_width beside the badge that
// counts the others.
@(private = "file")
stack_avatar_count :: proc(ui: ^gui.Ui, count: int, max_width: f32, theme: ^Popup_Chips_Theme) -> int {
	for shown := min(count, POPUP_CHIPS_MAX_AVATARS); shown > 0; shown -= 1 {
		if stack_width(ui, count, shown, theme) <= max_width do return shown
	}
	return 0
}

@(private = "file")
avatar :: proc(ui: ^gui.Ui, c: ^Popup_Chip, size: f32, margin_left: f32, ring: gui.Shadow, theme: ^Popup_Chips_Theme) {
	style := gui.Style {
		width       = gui.px(size),
		height      = gui.px(size),
		shrink      = 0,
		margin      = {left = gui.px(margin_left)},
		justify     = .Center,
		align_items = .Center,
	}
	if c.icon.key != 0 {
		_ = box(ui, style, {image = c.icon, radius = size / 2, shadow = ring}, key = c.id)
		return
	}
	if box(ui, style, {bg = c.avatar_color, radius = size / 2, shadow = ring}, key = c.id) {
		if len(c.letter) > 0 do label(ui, c.letter, theme.avatar_text, theme.avatar_font_size, .Bold)
	}
}

@(private = "file")
chip :: proc(ui: ^gui.Ui, c: ^Popup_Chip, theme: ^Popup_Chips_Theme, margin_left: f32 = 0) -> (clicked: bool) {
	style := gui.Style {
		height      = gui.px(theme.height),
		shrink      = 0,
		margin      = {left = gui.px(margin_left)},
		padding     = {left = gui.px(CHIP_PAD_LEFT), right = gui.px(CHIP_PAD_RIGHT)},
		align_items = .Center,
		column_gap  = gui.px(CHIP_GAP),
	}
	visual := gui.Visual {
		bg            = theme.bg,
		top_highlight = theme.top_highlight,
		bottom_shade  = theme.bottom_shade,
		border_color  = theme.open_border if c.open else theme.border,
		border_width  = theme.open_border_width if c.open else theme.border_width,
		radius        = theme.radius,
		shadow        = theme.shadow,
		cursor        = .Pointer,
		flags         = {.Hit},
	}
	n := gui.node_open(ui, "popup_chip", style, visual, key = c.id)
	defer gui.node_close(ui)

	avatar(ui, c, CHIP_AVATAR, 0, {}, theme)
	if len(c.label) > 0 do label(ui, c.label, theme.label_text, theme.font_size)
	if c.running {
		ring := gui.Visual {
			border_color = c.status_color if c.status_color != 0 else theme.running,
			border_width = CHIP_RUNNING_W,
			radius       = CHIP_RUNNING / 2,
		}
		if box(ui, {width = gui.px(CHIP_RUNNING), height = gui.px(CHIP_RUNNING), shrink = 0}, ring) {}
	}
	if len(c.status) > 0 {
		label(ui, c.status, c.status_color if c.status_color != 0 else theme.label_text, theme.font_size, .Semi_Bold)
	}
	return .Clicked in gui.response(ui, n)
}

@(private = "file")
avatar_stack :: proc(ui: ^gui.Ui, chips: []Popup_Chip, max_width: f32, theme: ^Popup_Chips_Theme) -> (clicked: bool) {
	style := gui.Style {
		height      = gui.px(theme.height),
		shrink      = 0,
		padding     = {left = gui.px(STACK_PAD_X), right = gui.px(STACK_PAD_X)},
		align_items = .Center,
	}
	visual := gui.Visual {
		bg            = theme.bg,
		top_highlight = theme.top_highlight,
		bottom_shade  = theme.bottom_shade,
		border_color  = theme.stack_border,
		border_width  = theme.border_width,
		radius        = theme.radius,
		shadow        = theme.shadow,
		cursor        = .Pointer,
		flags         = {.Hit},
	}
	n := gui.node_open(ui, "popup_stack", style, visual)
	defer gui.node_close(ui)
	r := gui.response(ui, n)

	ring := gui.Shadow{spread = STACK_RING_W, color = theme.avatar_ring}
	ov := _stack_overlap(theme)
	shown := stack_avatar_count(ui, len(chips), max_width, theme)
	for &c, i in chips[:shown] do avatar(ui, &c, STACK_AVATAR, -ov if i > 0 else 0, ring, theme)

	if len(chips) > shown {
		more_style := gui.Style {
			height      = gui.px(STACK_AVATAR),
			min_width   = gui.px(STACK_AVATAR),
			shrink      = 0,
			margin      = {left = gui.px(-ov if shown > 0 else 0)},
			padding     = {left = gui.px(STACK_MORE_PAD_X), right = gui.px(STACK_MORE_PAD_X)},
			justify     = .Center,
			align_items = .Center,
		}
		more_visual := gui.Visual {
			bg     = theme.more_hover_bg if .Hovered in r else theme.more_bg,
			radius = STACK_AVATAR / 2,
			shadow = ring,
		}
		if box(ui, more_style, more_visual) {
			buf: [STACK_MORE_BYTES]u8 // node_open copies the text
			label(ui, more_text(&buf, len(chips) - shown), theme.label_text, theme.avatar_font_size, .Bold)
		}
	}
	return .Clicked in r
}

popup_chips :: proc(ui: ^gui.Ui, props: Popup_Chips_Props, key: u64 = 0, loc := #caller_location) -> (res: Popup_Chips_Result) {
	if ui == nil || len(props.chips) == 0 do return
	props := props
	theme := popup_chips_theme_resolve(props.theme)

	// A box without a width at right_x: Flex_End lets its content run out to the left.
	style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(props.right_x), top = gui.px(props.y)},
		width       = gui.px(0),
		height      = gui.px(theme.height),
		justify     = .Flex_End,
		align_items = .Center,
		column_gap  = gui.px(theme.gap),
	}
	gui.node_open(ui, "popup_chips", style, {opacity = min(props.opacity, 1) if props.opacity > 0 else f32(1)}, key = key, loc = loc)
	defer gui.node_close(ui)

	if !chips_fit(ui, &props, &theme) {
		res.overflow_clicked = avatar_stack(ui, props.chips, props.max_width, &theme)
		return
	}
	for &c, i in props.chips {
		ml := -theme.chip_overlap if (i > 0 && theme.chip_overlap > 0) else f32(0)
		if chip(ui, &c, &theme, ml) do res.clicked, res.clicked_id = true, c.id
	}
	return
}
