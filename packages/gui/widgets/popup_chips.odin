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
	icon:         gui.Image_Ref, // key != 0 draws an icon instead of the letter avatar
	letter:       string, // in the avatar; may be empty
	label:        string, // may be empty
	avatar_color: gui.Color,
	open:         bool, // draws the theme's open_border around the chip
	running:      bool, // draws a small spinner after the label
	status:       string, // after the label; may be empty
	status_color: gui.Color, // status and running spinner; 0 = theme.label_text and theme.running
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
	divider:           gui.Color,
	add_icon:          gui.Color,
	add_hover_bg:      gui.Color,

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
	divider           = 0xFFFFFF1A, // 10% white
	add_icon          = 0xA6ADC8FF, // subtext0
	add_hover_bg      = 0x45475A80, // surface1, 50%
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
STACK_MORE_BYTES :: 48 // "+" + digits or "<N> <label>"
@(private = "file")
STACK_COUNT_GAP :: f32(4)
@(private = "file")
STACK_DIVIDER_H :: f32(12)
@(private = "file")
STACK_ADD_SIZE :: f32(22)
@(private = "file")
STACK_ADD_ICON :: f32(14)

Popup_Chips_Props :: struct {
	right_x:                 f32, // right edge of the row
	y:                       f32,
	max_width:               f32,
	chips:                   []Popup_Chip, // empty: nothing is drawn
	opacity:                 f32, // 0 treated as 1: to hide the chips, do not build them
	always_stack:            bool, // always render as one compact avatar-stack pill
	clickable_stack_avatars: bool, // in stack mode, clicking an avatar selects that chip directly; badge opens overflow
	show_count:              bool, // in stack mode, show total count badge even when all avatars fit
	count_singular:          string, // optional unit label when total == 1 (e.g. "popup")
	count_plural:            string, // optional unit label when total != 1 (e.g. "popups")
	count_hint:              string, // optional hover tooltip for the stack count badge
	show_add_button:         bool, // in stack mode, include divider + inline add action inside the pill
	add_hint:                string, // optional hover tooltip for the inline add button
	theme:                   Popup_Chips_Theme, // zero = POPUP_CHIPS_THEME_DEFAULT
}

Popup_Chips_Result :: struct {
	clicked:          bool, // a chip was clicked: clicked_id
	clicked_id:       u64,
	overflow_clicked: bool, // the stack was clicked, on an avatar or on count/"+N"
	add_clicked:      bool, // the inline add button inside the stack pill was clicked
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
	if out.divider == 0 do out.divider = def.divider
	if out.add_icon == 0 do out.add_icon = def.add_icon
	if out.add_hover_bg == 0 do out.add_hover_bg = def.add_hover_bg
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
count_text :: proc(buf: ^[STACK_MORE_BYTES]u8, total, shown: int, singular := "", plural := "") -> string {
	if total > shown {
		buf[0] = '+'
		digits := strconv.write_int(buf[1:], i64(total - shown), 10)
		return string(buf[:1 + len(digits)])
	}
	digits := strconv.write_int(buf[:], i64(total), 10)
	n := len(digits)
	unit := singular if total == 1 else plural
	if len(unit) > 0 && n + 1 + len(unit) <= len(buf) {
		buf[n] = ' '
		n += 1
		n += copy(buf[n:], unit)
	}
	return string(buf[:n])
}

@(private = "file")
_stack_inline_add_w :: proc "contextless" (show_add: bool) -> f32 {
	if !show_add do return 0
	return STACK_COUNT_GAP + 1 + STACK_COUNT_GAP + STACK_ADD_SIZE
}

// stack_width is the width of the stack with shown avatars of count popups.
@(private = "file")
stack_width :: proc(ui: ^gui.Ui, count, shown: int, theme: ^Popup_Chips_Theme, show_count := false, show_add := false, singular := "", plural := "") -> f32 {
	ov := _stack_overlap(theme)
	width := 2 * STACK_PAD_X
	if shown > 0 {
		width += f32(shown) * (STACK_AVATAR - ov) + ov
	}
	has_badge := count > shown || show_count
	if has_badge {
		buf: [STACK_MORE_BYTES]u8
		text_w := gui.measure_text(ui, count_text(&buf, count, shown, singular, plural), theme.avatar_font_size).x
		badge_w := max(text_w + 2 * STACK_MORE_PAD_X, STACK_AVATAR)
		if shown > 0 {
			width += (STACK_COUNT_GAP if count == shown else -ov) + badge_w
		} else {
			width += badge_w
		}
	}
	width += _stack_inline_add_w(show_add)
	return width
}

// popup_chips_stack_width is the room the row needs once its chips are a stack:
// with every avatar the stack shows by itself. 0 without popups.
popup_chips_stack_width :: proc(ui: ^gui.Ui, count: int, theme: Popup_Chips_Theme = {}, show_count := false, show_add := false, singular := "", plural := "") -> f32 {
	if ui == nil || count <= 0 do return 0
	resolved := popup_chips_theme_resolve(theme)
	return stack_width(ui, count, min(count, POPUP_CHIPS_MAX_AVATARS), &resolved, show_count, show_add, singular, plural)
}

// stack_avatar_count is how many avatars fit max_width beside the badge that
// counts the others.
@(private = "file")
stack_avatar_count :: proc(ui: ^gui.Ui, count: int, max_width: f32, theme: ^Popup_Chips_Theme, show_count := false, show_add := false, singular := "", plural := "") -> int {
	for shown := min(count, POPUP_CHIPS_MAX_AVATARS); shown > 0; shown -= 1 {
		if stack_width(ui, count, shown, theme, show_count, show_add, singular, plural) <= max_width do return shown
	}
	return 0
}

@(private = "file")
avatar :: proc(ui: ^gui.Ui, c: ^Popup_Chip, size: f32, margin_left: f32, ring: gui.Shadow, theme: ^Popup_Chips_Theme, interactive := false) -> (clicked, hovered: bool, node: u32) {
	style := gui.Style {
		width       = gui.px(size),
		height      = gui.px(size),
		shrink      = 0,
		margin      = {left = gui.px(margin_left)},
		justify     = .Center,
		align_items = .Center,
	}
	if !interactive {
		if c.icon.key != 0 {
			// The ring is filled, so a transparent icon needs something between the two.
			_ = box(ui, style, {bg = theme.avatar_ring if ring.color != 0 else 0, image = c.icon, radius = icon_radius(size), shadow = ring}, key = c.id)
			return false, false, gui.NONE
		}
		if box(ui, style, {bg = c.avatar_color, radius = size / 2, shadow = ring}, key = c.id) {
			if len(c.letter) > 0 do label(ui, c.letter, theme.avatar_text, theme.avatar_font_size, .Bold)
		}
		return false, false, gui.NONE
	}

	n := gui.node_open(ui, "popup_stack_avatar", style, {}, key = c.id)
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	hovered = .Hovered in r
	vis := gui.Visual {
		radius = size / 2,
		shadow = gui.Shadow{spread = STACK_RING_W, color = theme.open_border} if hovered else ring,
		cursor = .Pointer,
		flags  = {.Hit},
	}
	if hovered {
		vis.border_color = theme.label_text
		vis.border_width = 1.5
		vis.offset = {0, -1.5}
	}
	if c.icon.key != 0 {
		vis.bg = theme.avatar_ring // as above
		vis.radius = icon_radius(size)
		vis.image = c.icon
		gui.node_set_visual(ui, n, vis)
	} else {
		vis.bg = c.avatar_color
		gui.node_set_visual(ui, n, vis)
		if len(c.letter) > 0 do label(ui, c.letter, theme.avatar_text, theme.avatar_font_size, .Bold)
	}
	return .Clicked in r, hovered, n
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
	if c.running do spinner(ui, CHIP_RUNNING, CHIP_RUNNING_W, c.status_color if c.status_color != 0 else theme.running)
	if len(c.status) > 0 {
		label(ui, c.status, c.status_color if c.status_color != 0 else theme.label_text, theme.font_size, .Semi_Bold)
	}
	return .Clicked in gui.response(ui, n)
}

@(private = "file")
_pc_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(base * clamp(a, 0, 1) * 255 + 0.5))
}

@(private = "file")
_inline_add_button :: proc(ui: ^gui.Ui, theme: ^Popup_Chips_Theme, hint: string = "") -> (clicked: bool) {
	style := gui.Style {
		width       = gui.px(STACK_ADD_SIZE),
		height      = gui.px(STACK_ADD_SIZE),
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
	}
	n := gui.node_open(ui, "popup_stack_add", style, {})
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	hovered := .Hovered in r
	gui.node_set_visual(ui, n, {
		bg     = theme.add_hover_bg if hovered else 0,
		radius = STACK_ADD_SIZE / 2,
		cursor = .Pointer,
		flags  = {.Hit},
	})
	fg := theme.label_text if hovered else theme.add_icon
	cutout := _pc_alpha(theme.bg, 1.0)
	gui.node_open(ui, "psa_icon", {width = gui.px(STACK_ADD_ICON), height = gui.px(STACK_ADD_ICON), shrink = 0}, {})
	gui.node_open(ui, "psa_pane", {position = .Absolute, inset = {left = gui.px(0.5), top = gui.px(1.5)}, width = gui.px(13), height = gui.px(11)}, {
		border_color = _pc_alpha(fg, 0.45),
		border_width = 1.0,
		border_dash  = {2.5, 2.0},
		radius       = 2.0,
	})
	gui.node_close(ui)
	gui.node_open(ui, "psa_card", {position = .Absolute, inset = {left = gui.px(3.0), top = gui.px(3.8)}, width = gui.px(8.0), height = gui.px(6.5)}, {
		bg           = cutout,
		border_color = fg,
		border_width = 1.15,
		radius       = 1.5,
	})
	gui.node_close(ui)
	gui.node_open(ui, "psa_bar", {position = .Absolute, inset = {left = gui.px(4.1), top = gui.px(4.8)}, width = gui.px(5.8), height = gui.px(1.5)}, {
		bg     = fg,
		radius = 0.5,
	})
	gui.node_close(ui)
	gui.node_close(ui)
	if hovered && len(hint) > 0 {
		hint_h :: f32(20)
		hint_w := gui.measure_text(ui, hint, theme.avatar_font_size).x + 14
		gui.node_open(ui, "psa_hint", {
			position    = .Absolute,
			inset       = {left = gui.px(STACK_ADD_SIZE - hint_w), top = gui.px(STACK_ADD_SIZE + 8)},
			width       = gui.px(hint_w),
			height      = gui.px(hint_h),
			justify     = .Center,
			align_items = .Center,
		}, {
			bg            = theme.bg,
			top_highlight = theme.top_highlight,
			border_color  = theme.border,
			border_width  = 1,
			radius        = hint_h / 2,
			shadow        = theme.shadow,
		})
		label(ui, hint, theme.label_text, theme.avatar_font_size, .Medium)
		gui.node_close(ui)
	}
	return .Clicked in r
}

@(private = "file")
_draw_stack_hint :: proc(ui: ^gui.Ui, text: string, anchor: gui.Layout_Rect, stack_rect: gui.Layout_Rect, theme: ^Popup_Chips_Theme) {
	if ui == nil || len(text) == 0 || anchor.w <= 0 || stack_rect.w <= 0 do return
	hint_h :: f32(20)
	hint_w := gui.measure_text(ui, text, theme.avatar_font_size).x + 14
	abs_x := clamp(anchor.x + anchor.w * 0.5 - hint_w * 0.5, f32(8), max(f32(8), ui.width - 8 - hint_w))
	rel_x := abs_x - stack_rect.x
	gui.node_open(ui, "popup_stack_hint", {
		position    = .Absolute,
		inset       = {left = gui.px(rel_x), top = gui.px(theme.height + 6)},
		width       = gui.px(hint_w),
		height      = gui.px(hint_h),
		justify     = .Center,
		align_items = .Center,
	}, {
		bg            = theme.bg,
		top_highlight = theme.top_highlight,
		border_color  = theme.border,
		border_width  = 1,
		radius        = hint_h / 2,
		shadow        = theme.shadow,
	})
	label(ui, text, theme.label_text, theme.avatar_font_size, .Medium)
	gui.node_close(ui)
}

@(private = "file")
avatar_stack :: proc(ui: ^gui.Ui, props: ^Popup_Chips_Props, theme: ^Popup_Chips_Theme) -> (clicked: bool, clicked_id: u64, stack_clicked, add_clicked: bool) {
	chips := props.chips
	any_open := false
	for &c in chips do if c.open { any_open = true; break }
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
		border_color  = theme.open_border if any_open else theme.stack_border,
		border_width  = theme.open_border_width if any_open else theme.border_width,
		radius        = theme.radius,
		shadow        = theme.shadow,
	}
	separate_targets := props.clickable_stack_avatars
	if !props.show_add_button && !separate_targets {
		visual.cursor = .Pointer
		visual.flags = {.Hit}
	}
	n := gui.node_open(ui, "popup_stack", style, visual)
	defer gui.node_close(ui)

	trigger_n := n
	if props.show_add_button && !separate_targets {
		trigger_n = gui.node_open(ui, "popup_stack_trigger", {
			height      = gui.px(theme.height),
			align_items = .Center,
		}, {cursor = .Pointer, flags = {.Hit}})
	}
	r := gui.response(ui, trigger_n) if !separate_targets else gui.Response{}

	ring := gui.Shadow{spread = STACK_RING_W, color = theme.avatar_ring}
	open_ring := gui.Shadow{spread = STACK_RING_W, color = theme.open_border}
	ov := _stack_overlap(theme)
	shown := stack_avatar_count(ui, len(chips), props.max_width, theme, props.show_count, props.show_add_button, props.count_singular, props.count_plural)

	hint_text := ""
	hint_anchor: gui.Layout_Rect
	for &c, i in chips[:shown] {
		av_clicked, av_hov, av_node := avatar(ui, &c, STACK_AVATAR, -ov if i > 0 else 0, open_ring if c.open else ring, theme, separate_targets)
		if av_clicked {
			clicked = true
			clicked_id = c.id
		}
		if av_hov && separate_targets {
			if ar, ok := gui.node_rect(ui, av_node); ok {
				hint_text = c.label if len(c.label) > 0 else "Popup"
				hint_anchor = ar
			}
		}
	}

	has_badge := len(chips) > shown || props.show_count
	if has_badge {
		ml := f32(0)
		if shown > 0 {
			ml = STACK_COUNT_GAP if len(chips) == shown else -ov
		}
		more_style := gui.Style {
			height      = gui.px(STACK_AVATAR),
			min_width   = gui.px(STACK_AVATAR),
			shrink      = 0,
			margin      = {left = gui.px(ml)},
			padding     = {left = gui.px(STACK_MORE_PAD_X), right = gui.px(STACK_MORE_PAD_X)},
			justify     = .Center,
			align_items = .Center,
		}
		if separate_targets {
			bn := gui.node_open(ui, "popup_stack_more", more_style, {})
			br := gui.response(ui, bn)
			bhov := .Hovered in br
			gui.node_set_visual(ui, bn, {
				bg           = theme.more_hover_bg if bhov else theme.more_bg,
				border_color = theme.open_border if bhov else 0,
				border_width = 1 if bhov else 0,
				radius       = STACK_AVATAR / 2,
				shadow       = ring if len(chips) > shown else {},
				cursor       = .Pointer,
				flags        = {.Hit},
			})
			buf: [STACK_MORE_BYTES]u8
			label(ui, count_text(&buf, len(chips), shown, props.count_singular, props.count_plural), theme.label_text, theme.avatar_font_size, .Bold)
			gui.node_close(ui)
			if .Clicked in br do stack_clicked = true
			if bhov && len(props.count_hint) > 0 {
				if br_rect, ok := gui.node_rect(ui, bn); ok {
					hint_text = props.count_hint
					hint_anchor = br_rect
				}
			}
		} else {
			more_visual := gui.Visual {
				bg     = theme.more_hover_bg if .Hovered in r else theme.more_bg,
				radius = STACK_AVATAR / 2,
				shadow = ring if len(chips) > shown else {},
			}
			if box(ui, more_style, more_visual) {
				buf: [STACK_MORE_BYTES]u8 // node_open copies the text
				label(ui, count_text(&buf, len(chips), shown, props.count_singular, props.count_plural), theme.label_text, theme.avatar_font_size, .Bold)
			}
		}
	}
	if props.show_add_button {
		if !separate_targets do gui.node_close(ui)
		if box(ui, {
			width  = gui.px(1),
			height = gui.px(STACK_DIVIDER_H),
			shrink = 0,
			margin = {left = gui.px(STACK_COUNT_GAP), right = gui.px(STACK_COUNT_GAP)},
		}, {bg = theme.divider}) {}
		add_clicked = _inline_add_button(ui, theme, props.add_hint)
	}
	if len(hint_text) > 0 {
		if sr, ok := gui.node_rect(ui, n); ok {
			_draw_stack_hint(ui, hint_text, hint_anchor, sr, theme)
		}
	}
	if !separate_targets && .Clicked in r do stack_clicked = true
	return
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

	if props.always_stack || !chips_fit(ui, &props, &theme) {
		res.clicked, res.clicked_id, res.overflow_clicked, res.add_clicked = avatar_stack(ui, &props, &theme)
		return
	}
	for &c, i in props.chips {
		ml := -theme.chip_overlap if (i > 0 && theme.chip_overlap > 0) else f32(0)
		if chip(ui, &c, &theme, ml) do res.clicked, res.clicked_id = true, c.id
	}
	return
}
