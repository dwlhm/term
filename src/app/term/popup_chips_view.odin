package term

// Popup chips (chrome-on-demand 9c): the active tab's popups at the right end of the top bar.
// The identity pill and the toast come first; the chips get the width that is left.

import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"

// More chips than a top bar has room for. Popups past it are only missing from the "+N" count.
POPUP_CHIPS_CAP :: 64

@(private = "file")
POPUP_CHIPS_MARGIN :: f32(8) // logical pixels: to the window's edge, and to the pill or toast
// Tight, slightly overlapping popup pills and avatar stack while keeping labels clear.
POPUP_CHIPS_TERM_THEME :: gui_widgets.Popup_Chips_Theme {
	bg                = 0x313244F0,
	top_highlight     = 0xFFFFFF17,
	bottom_shade      = 0x00000059,
	border            = 0xFFFFFF12,
	stack_border      = 0xFFFFFF14,
	open_border       = 0x89B4FAFF,
	shadow            = {offset = {0, 4}, blur = 14, color = 0x00000066},
	avatar_text       = 0x11111BFF,
	avatar_ring       = 0x313244FF,
	label_text        = 0xCDD6F4FF,
	running           = 0x89B4FAFF,
	more_bg           = 0x45475AFF,
	more_hover_bg     = 0x585B70FF,
	border_width      = 1,
	open_border_width = 1.5,
	height            = 30,
	radius            = 15,
	gap               = 0,
	chip_overlap      = 4, // leaves 7 px right padding clearance past each label
	stack_overlap     = 6, // 22 px avatars with 2 px ring stay clearly readable
	font_size         = 11,
	avatar_font_size  = 10,
}
TOP_BAR_NEW_POPUP_SIZE :: f32(30) // matches POPUP_CHIPS_THEME_DEFAULT.height
TOP_BAR_NEW_POPUP_RESERVE :: TOP_BAR_NEW_POPUP_SIZE + POPUP_CHIPS_MARGIN
@(private = "file")
NEW_POPUP_LABEL :: "New Popup"
@(private = "file")
NEW_POPUP_LABEL_FONT :: f32(11)
@(private = "file")
NEW_POPUP_PAD_LEFT :: f32(8)
@(private = "file")
NEW_POPUP_PAD_RIGHT :: f32(11)
@(private = "file")
NEW_POPUP_ICON_BOX :: f32(15)
@(private = "file")
NEW_POPUP_GAP :: f32(5)
@(private = "file")
NEW_POPUP_HINT_H :: f32(20)
@(private = "file")
NEW_POPUP_HINT_PAD_X :: f32(8)
@(private = "file")
NEW_POPUP_HINT_FONT :: f32(10)
@(private = "file")
NEW_POPUP_HINT_GAP :: f32(5)
@(private = "file")
NEW_POPUP_BUTTON_HOVER_BG :: gui.Color(0x45475AF0) // surface1, 0.94

// top_bar_new_popup_width returns the logical width of the standalone New Popup pill
// (without any outer gap).
top_bar_new_popup_width :: proc(ui: ^gui.Ui, compact: bool) -> f32 {
	if ui == nil || compact do return TOP_BAR_NEW_POPUP_SIZE
	label_w := gui.measure_text(ui, NEW_POPUP_LABEL, NEW_POPUP_LABEL_FONT).x
	return NEW_POPUP_PAD_LEFT + NEW_POPUP_ICON_BOX + NEW_POPUP_GAP + label_w + NEW_POPUP_PAD_RIGHT
}

// top_bar_new_popup_reserve returns the right-edge space (button width + gap) reserved for the
// New Popup pill. When compact is false it includes the "New Popup" label width.
top_bar_new_popup_reserve :: proc(ui: ^gui.Ui, window_w: f32, compact: bool) -> f32 {
	if ui == nil || window_w <= 2 * POPUP_CHIPS_MARGIN + TOP_BAR_NEW_POPUP_SIZE do return 0
	if compact do return TOP_BAR_NEW_POPUP_RESERVE
	return top_bar_new_popup_width(ui, false) + POPUP_CHIPS_MARGIN
}

// Catppuccin Mocha accents.
@(private = "file", rodata)
POPUP_AVATAR_COLORS := [?]gui.Color {
	0xA6E3A1FF, // green
	0xFAB387FF, // peach
	0x89DCEBFF, // sky
	0xCBA6F7FF, // mauve
	0xF5C2E7FF, // pink
	0xF9E2AFFF, // yellow
}

// Popup_Chips_View must not move once filled: the chips' letters point into it, and their
// labels into the surfaces and panes.
Popup_Chips_View :: struct {
	chips:   [POPUP_CHIPS_CAP]gui_widgets.Popup_Chip,
	targets: [POPUP_CHIPS_CAP]Overview_Target, // targets[i] is chips[i]'s
	letters: [POPUP_CHIPS_CAP][utf8.UTF_MAX]u8,
	count:   int,
}

// popup_chips_view fills v with the active tab's visible popups, in the Overview's order. What
// v held before does not matter.
popup_chips_view :: proc(v: ^Popup_Chips_View, tabs: ^tabs_feat.Tabs_Manager, mux: ^mux_feat.Multiplexer, icons: ^Program_Icon_Store = nil) {
	v.count = 0
	if tabs == nil || mux == nil do return
	_, tab := tabs_feat.tabs_manager_get_active(tabs)
	found := min(tab_popups(mux, tab, v.targets[:]), POPUP_CHIPS_CAP)
	focused := mux_feat.multiplexer_get_focused_pane(mux)
	p := term_palette()
	for &target, i in v.targets[:found] {
		root := mux_feat.multiplexer_get_pane(mux, target.pane_id)
		label := popup_label(root, target.surface_id)
		v.chips[i] = {
			id           = _card_id(&target),
			icon         = program_icon_ref(icons, root.session),
			letter       = _avatar_letter(&v.letters[i], label),
			label        = label,
			avatar_color = term_color(p.popup_avatars[(target.pane_id + u32(target.surface_id)) % len(p.popup_avatars)]),
			open         = focused != nil && focused.session == root.session && focused.surface_id == target.surface_id,
		}
		// A minimized popup has no frame to show its status on.
		if pane := mux_feat.multiplexer_find_surface_pane(mux, root.session, target.surface_id); pane != nil && pane.is_minimized {
			#partial switch popup_status(root.session) {
			case .Failed:
				v.chips[i].status, v.chips[i].status_color = POPUP_FAILED_LABEL, term_color(p.danger)
			case .Running:
				v.chips[i].running = true
			}
		}
	}
	v.count = found
}

@(private = "file")
_avatar_letter :: proc(buf: ^[utf8.UTF_MAX]u8, label: string) -> string {
	first, size := utf8.decode_rune(strings.trim_space(label))
	if size == 0 do return ""
	n: int
	buf^, n = utf8.encode_rune(unicode.to_upper(first))
	return string(buf[:n])
}

// popup_chips_room is where the row of chips ends and how wide it may be. toast_right is the
// right edge of the toast, 0 without one. reserve_right leaves room at the far right edge
// (e.g. for the New Popup button).
popup_chips_room :: proc(window_w: f32, pill: gui.Layout_Rect, toast_right: f32, reserve_right: f32 = 0) -> (right_x, max_width: f32) {
	right_x = window_w - POPUP_CHIPS_MARGIN - reserve_right
	left_x := max(pill.x + pill.w, toast_right) + POPUP_CHIPS_MARGIN
	return right_x, max(0, right_x - left_x)
}

// popup_chips_sig hashes what the chips show, so that a change asks for a frame. Where they
// are follows the pill and the toast, which have hashes of their own.
popup_chips_sig :: proc(v: ^Popup_Chips_View) -> u64 {
	mix :: proc(p, v: u64) -> u64 { return (p ~ v) * 0x100000001B3 }
	p: u64 = 0xCBF29CE484222325
	for chip in v.chips[:v.count] {
		p = mix(p, chip.id)
		p = mix(p, chip.icon.key)
		p = mix(p, u64(chip.icon.version))
		p = mix(p, u64(1 if chip.open else 0) | u64(1 if chip.running else 0) << 1 | u64(len(chip.status)) << 2)
		p = mix(p, u64(len(chip.label))) // keeps neighbouring labels apart
		for b in transmute([]u8)chip.label do p = mix(p, u64(b))
	}
	return p
}

// popup_chips_build draws the chips level with pill. clicked is the popup of the clicked chip,
// of kind None without a click.
popup_chips_build :: proc(
	ui: ^gui.Ui,
	v: ^Popup_Chips_View,
	window_w: f32,
	pill: gui.Layout_Rect,
	toast_right, opacity: f32,
	reserve_right: f32 = 0,
) -> (clicked: Overview_Target, overflow_clicked: bool) {
	right_x, max_width := popup_chips_room(window_w, pill, toast_right, reserve_right)
	theme := term_popup_chips_theme(term_palette())
	res := gui_widgets.popup_chips(ui, {
		right_x   = right_x,
		y         = pill.y + (pill.h - theme.height) / 2,
		max_width = max_width,
		chips     = v.chips[:v.count],
		opacity   = opacity,
		theme     = theme,
	})
	if res.clicked {
		for chip, i in v.chips[:v.count] do if chip.id == res.clicked_id do clicked = v.targets[i]
	}
	return clicked, res.overflow_clicked
}

@(private = "file")
_np_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(base * clamp(a, 0, 1) * 255 + 0.5))
}

// popup_chips_unified_width is the width of the single unified popup pill (stacked avatars +
// count + inline New Popup button when count > 0, or standalone New Popup pill when count == 0).
popup_chips_unified_width :: proc(ui: ^gui.Ui, count: int, compact: bool) -> f32 {
	if ui == nil do return 0
	if count <= 0 do return top_bar_new_popup_width(ui, compact)
	theme := term_popup_chips_theme(term_palette())
	if compact {
		return gui_widgets.popup_chips_stack_width(ui, count, theme, show_count = true, show_add = true)
	}
	return gui_widgets.popup_chips_stack_width(ui, count, theme, show_count = true, show_add = true, singular = "popup", plural = "popups")
}

// popup_chips_build_unified draws the single unified popup pill ending at right_x:
//   - count > 0: one stacked-avatar pill where each avatar opens its popup directly,
//     the count badge opens the popup list popover, and the inline "+" creates a popup.
//   - count == 0: standalone New Popup pill ending at right_x
popup_chips_build_unified :: proc(
	ui: ^gui.Ui,
	v: ^Popup_Chips_View,
	right_x, y, pill_h, max_width, opacity: f32,
	compact_empty: bool,
) -> (clicked: Overview_Target, stack_clicked, new_clicked: bool) {
	if ui == nil do return {}, false, false
	if v == nil || v.count == 0 {
		btn_w := top_bar_new_popup_width(ui, compact_empty)
		if btn_w > max_width && !compact_empty {
			compact_empty_eff := true
			return {}, false, top_bar_new_popup_button_at(ui, right_x, y, pill_h, opacity, compact_empty_eff)
		}
		return {}, false, top_bar_new_popup_button_at(ui, right_x, y, pill_h, opacity, compact_empty)
	}
	theme := term_popup_chips_theme(term_palette())
	res := gui_widgets.popup_chips(ui, {
		right_x                 = right_x,
		y                       = y + (pill_h - theme.height) / 2,
		max_width               = max_width,
		chips                   = v.chips[:v.count],
		opacity                 = opacity,
		always_stack            = true,
		clickable_stack_avatars = true,
		show_count              = true,
		count_singular          = "" if compact_empty else "popup",
		count_plural            = "" if compact_empty else "popups",
		count_hint              = "Show all popups",
		show_add_button         = true,
		add_hint                = NEW_POPUP_LABEL,
		theme                   = theme,
	})
	if res.clicked {
		for chip, i in v.chips[:v.count] do if chip.id == res.clicked_id do clicked = v.targets[i]
	}
	return clicked, res.overflow_clicked, res.add_clicked
}

// top_bar_new_popup_button_at draws the standalone New Popup pill whose right edge is right_x.
top_bar_new_popup_button_at :: proc(ui: ^gui.Ui, right_x, pill_y, pill_h, opacity: f32, compact: bool) -> (clicked: bool) {
	if ui == nil || right_x <= TOP_BAR_NEW_POPUP_SIZE do return false
	p := term_palette()
	theme := term_popup_chips_theme(p)
	btn_w := top_bar_new_popup_width(ui, compact)
	x := right_x - btn_w
	y := pill_y + (pill_h - TOP_BAR_NEW_POPUP_SIZE) / 2
	style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(x), top = gui.px(y)},
		width       = gui.px(btn_w),
		height      = gui.px(TOP_BAR_NEW_POPUP_SIZE),
		direction   = .Row,
		justify     = .Center,
		align_items = .Center,
		column_gap  = gui.px(NEW_POPUP_GAP),
		padding     = {} if compact else {left = gui.px(NEW_POPUP_PAD_LEFT), right = gui.px(NEW_POPUP_PAD_RIGHT)},
	}
	n := gui.node_open(ui, "top_bar_new_popup", style, {})
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	hovered := .Hovered in r
	hover_bg := gui.Color((p.surface_raised & ~u32(0xFF)) | 0xF0)
	bg := hover_bg if hovered else theme.bg
	gui.node_set_visual(ui, n, {
		bg            = bg,
		top_highlight = theme.top_highlight,
		bottom_shade  = theme.bottom_shade,
		border_color  = theme.open_border if hovered else theme.border,
		border_width  = theme.border_width,
		radius        = TOP_BAR_NEW_POPUP_SIZE / 2,
		shadow        = theme.shadow,
		opacity       = clamp(opacity, f32(0), f32(1)),
		cursor        = .Pointer,
		flags         = {.Hit},
	})

	fg := theme.label_text
	cutout := _np_alpha(bg, 1.0)
	gui.node_open(ui, "np_icon", {width = gui.px(NEW_POPUP_ICON_BOX), height = gui.px(NEW_POPUP_ICON_BOX), shrink = 0}, {})
	gui.node_open(ui, "np_ic_pane", {position = .Absolute, inset = {left = gui.px(0.5), top = gui.px(1.5)}, width = gui.px(14), height = gui.px(12)}, {
		border_color = _np_alpha(fg, 0.45),
		border_width = 1.0,
		border_dash  = {2.5, 2.0},
		radius       = 2.2,
	})
	gui.node_close(ui)
	gui.node_open(ui, "np_ic_card", {position = .Absolute, inset = {left = gui.px(3.25), top = gui.px(4.0)}, width = gui.px(8.5), height = gui.px(7.0)}, {
		bg           = cutout,
		border_color = fg,
		border_width = 1.2,
		radius       = 1.6,
	})
	gui.node_close(ui)
	gui.node_open(ui, "np_ic_bar", {position = .Absolute, inset = {left = gui.px(4.35), top = gui.px(5.0)}, width = gui.px(6.3), height = gui.px(1.7)}, {
		bg     = fg,
		radius = 0.5,
	})
	gui.node_close(ui)
	gui.node_close(ui)

	if !compact {
		gui.node_open(ui, "np_label", {shrink = 0}, {text_color = fg, font_size = NEW_POPUP_LABEL_FONT, font_weight = .Medium}, NEW_POPUP_LABEL)
		gui.node_close(ui)
	} else if hovered {
		hint_w := gui.measure_text(ui, NEW_POPUP_LABEL, NEW_POPUP_HINT_FONT).x + 2 * NEW_POPUP_HINT_PAD_X
		hint_style := gui.Style {
			position    = .Absolute,
			inset       = {left = gui.px(btn_w - hint_w), top = gui.px(TOP_BAR_NEW_POPUP_SIZE + NEW_POPUP_HINT_GAP)},
			width       = gui.px(hint_w),
			height      = gui.px(NEW_POPUP_HINT_H),
			justify     = .Center,
			align_items = .Center,
		}
		gui.node_open(ui, "top_bar_new_popup_hint", hint_style, {
			bg            = theme.bg,
			top_highlight = theme.top_highlight,
			border_color  = theme.border,
			border_width  = 1,
			radius        = NEW_POPUP_HINT_H / 2,
			shadow        = theme.shadow,
		})
		gui.node_open(ui, "top_bar_new_popup_hint_text", {shrink = 0}, {text_color = fg, font_size = NEW_POPUP_HINT_FONT, font_weight = .Medium}, NEW_POPUP_LABEL)
		gui.node_close(ui)
		gui.node_close(ui)
	}
	return .Clicked in r
}

// top_bar_new_popup_button draws the "New Popup" pill at the far right edge of the top bar,
// vertically centered with pill.
top_bar_new_popup_button :: proc(ui: ^gui.Ui, window_w: f32, pill: gui.Layout_Rect, opacity: f32, compact: bool) -> (clicked: bool) {
	if ui == nil || window_w <= 2 * POPUP_CHIPS_MARGIN + TOP_BAR_NEW_POPUP_SIZE do return false
	return top_bar_new_popup_button_at(ui, window_w - POPUP_CHIPS_MARGIN, pill.y, pill.h, opacity, compact)
}
