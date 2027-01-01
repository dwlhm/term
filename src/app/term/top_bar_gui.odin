package term

// Top bar navigation (chrome-on-demand 9a revision):
//   Left Pill 1 : Group Switcher (ALWAYS: macOS traffic lights + General + groups + New Group)
//   Left Pill 2 : Active-Group Tab Strip (ALWAYS: tabs of active group/General + inline status + New Tab)
//   Middle      : Attention Toast (off-group urgent tabs / active-tab notice)
//   Right-Inner : Unified Single Popup Pill (stacked avatars + count + inline New Popup)
//   Far-Right   : Ghost Flat Global Zone (hairline + Background Sessions + Overview grid)
//   Popovers    : Lightweight floating Popup Picker & Background Sessions Popover
//
// Zero steady-state heap allocations; all drawing and hit testing go through packages/gui.

import "core:fmt"
import "core:strconv"
import "core:unicode/utf8"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import hl "../../../packages/headless"
import extension "../../../packages/vt/extension"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"

TOP_BAR_MAX_VISIBLE_TABS :: 64
TOP_BAR_MAX_GROUPS :: 64
TOP_BAR_MAX_BG_SELECT :: APP_QUIT_MAX

Top_Bar_Drag_Kind :: enum u8 { None, Tab, Group }

Top_Bar_Scroll_State :: struct {
	group_scroll_x:       f32,
	tab_scroll_x:         f32,
	last_active_group_id: u32,
	last_active_group_w:  f32,
	last_group_vp_w:      f32,
	last_active_tab_id:   u32,
	last_active_tab_w:    f32,
	last_tab_vp_w:        f32,
	// M2: pointer drag-to-reorder state for Pill 1 (groups) and Pill 2 (tabs).
	drag_kind:            Top_Bar_Drag_Kind,
	drag_id:              u32,
	drag_press_x:         f32,
	drag_active:          bool,
	group_slide:          Active_Slide,
	tab_slide:            Active_Slide,
}

Top_Bar_Bg_Select_State :: struct {
	active:   bool,
	ids:      [TOP_BAR_MAX_BG_SELECT]u32,
	count:    int,
	scroll_y: f32,
}

top_bar_bg_select_reset :: proc "contextless" (s: ^Top_Bar_Bg_Select_State) {
	if s == nil do return
	s.active = false
	s.count = 0
}

// _tb_truncate_text fits text into max_w logical pixels using gui.measure_text,
// appending "…" on a valid UTF-8 boundary when truncated. Zero heap allocations.
@(private = "file")
_tb_truncate_text :: proc(ui: ^gui.Ui, text: string, font_size, max_w: f32, buf: []u8) -> string {
	if len(text) == 0 || max_w <= 0 || ui == nil do return text
	if gui.measure_text(ui, text, font_size).x <= max_w do return text
	ELLIPSIS :: "…"
	ell_w := gui.measure_text(ui, ELLIPSIS, font_size).x
	if ell_w >= max_w || len(buf) < len(ELLIPSIS) do return ELLIPSIS
	target_w := max_w - ell_w
	best := 0
	for i := 0; i < len(text); {
		next := i + 1
		for next < len(text) && (text[next] & 0xC0) == 0x80 do next += 1
		if next + len(ELLIPSIS) > len(buf) do break
		if gui.measure_text(ui, text[:next], font_size).x > target_w do break
		best = next
		i = next
	}
	n := copy(buf[:], text[:best])
	n += copy(buf[n:], ELLIPSIS)
	return string(buf[:n])
}

@(private = "file")
TB_GENERAL_LABEL :: "General"
@(private = "file")
TB_GROUP_BTN_H :: f32(26)
@(private = "file")
TB_GROUP_PAD_X :: f32(10)
@(private = "file")
TB_GROUP_DOT :: f32(8)
@(private = "file")
TB_GROUP_GAP :: f32(6)
@(private = "file")
TB_GROUP_FONT :: TOP_BAR_NAME_FONT
@(private = "file")
TB_GROUP_COUNT_FONT :: TOP_BAR_META_FONT
@(private = "file")
TB_GROUP_PILL_SHARE :: f32(0.42) // of the room left of the toast, however many tabs there are
@(private = "file")
TB_GROUP_PILL_MAX :: f32(0.45) // of the window, when the tabs need little
@(private = "file")
TB_GROUP_NAME_MAX :: f32(150)
// Opacity of the group's color in the active item.
@(private = "file")
TB_GROUP_FILL :: f32(0.20)
@(private = "file")
TB_GROUP_FILL_HOVER :: f32(0.12) // on top of TB_GROUP_FILL
@(private = "file")
TB_GROUP_RIM :: f32(0.45)

@(private = "file")
TB_STRIP_PAD :: f32(3)
@(private = "file")
TB_TAB_H :: f32(28)
@(private = "file")
TB_TAB_PAD_X :: f32(9)
@(private = "file")
TB_TAB_GAP :: f32(6)
@(private = "file")
TB_TAB_ICON :: f32(18)
@(private = "file")
TB_TAB_ICON_RADIUS :: f32(5)
@(private = "file")
TB_TAB_ICON_FONT :: f32(11)
@(private = "file")
TB_TAB_FONT :: TOP_BAR_NAME_FONT
@(private = "file")
TB_TAB_STATUS_FONT :: TOP_BAR_META_FONT
@(private = "file")
TB_TAB_MAX_W :: f32(220)
@(private = "file")
TB_TAB_SCROLL_CAP :: f32(176)
@(private = "file")
TB_TAB_SHRINK_MIN :: f32(112)
// A hovered tab narrower than this gives up its status word for the × button.
@(private = "file")
TB_TAB_STATUS_AND_CLOSE_W :: f32(140)
@(private = "file")
TB_TAB_MIN_W :: f32(84)
@(private = "file")
TB_OVERFLOW_H :: f32(24)
@(private = "file")
TB_OVERFLOW_PAD_X :: f32(7)
@(private = "file")
TB_OVERFLOW_FONT :: TOP_BAR_META_FONT
@(private = "file")
TB_TAB_CLOSE_SIZE :: f32(18)
@(private = "file")
TB_TAB_CLOSE_FONT :: f32(14)
@(private = "file")
TB_NEW_TAB_SIZE :: f32(28)
@(private = "file")
TB_NEW_TAB_FONT :: f32(18)
@(private = "file")
TB_RING_SIZE :: f32(9)
@(private = "file")
TB_RING_W :: f32(1.5)

@(private = "file")
TB_GLOBAL_H :: f32(28)
@(private = "file")
TB_GLOBAL_RADIUS :: f32(6)
@(private = "file")
TB_GLOBAL_PAD_X :: f32(8)
@(private = "file")
TB_GLOBAL_ICON :: f32(16)
// The two global icons are drawn on a 13-unit grid, scaled to TB_GLOBAL_ICON.
@(private = "file")
TB_GLOBAL_ICON_UNIT :: TB_GLOBAL_ICON / 13
@(private = "file")
TB_GLOBAL_FONT :: TOP_BAR_NAME_FONT
@(private = "file")
TB_GLOBAL_SEP_H :: f32(16)
@(private = "file")
TB_GLOBAL_GAP :: f32(2)

@(private = "file")
TB_POPOVER_TOP_GAP :: f32(6)
@(private = "file")
TB_POPOVER_RADIUS :: f32(11)
@(private = "file")
TB_POPOVER_PAD :: f32(6)
@(private = "file")
TB_POPOVER_ROW_PAD :: f32(8)
@(private = "file")
TB_POPOVER_HEAD_BTN_H :: f32(22)
@(private = "file")
TB_POPOVER_POPUPS_W :: f32(290)
@(private = "file")
TB_POPOVER_BG_W :: f32(384)
@(private = "file")
TB_POPOVER_MAX_H :: f32(380)
@(private = "file")
TB_PP_ROW_H :: f32(32)
@(private = "file")
TB_PP_ROW_GAP :: f32(2)
@(private = "file")
TB_PP_ROW_PAD_RIGHT :: f32(12) // keeps × clear of the scrollbar
@(private = "file")
TB_PP_LIST_MAX_H :: f32(320) // ends within a row, which shows that there is more

Top_Bar_Popover_Kind :: enum u8 {
	None,
	Popups,
	Background,
}

Top_Bar_Result :: struct {
	// Left pills: groups & tabs
	select_group_id:      u32,
	select_ungrouped:     bool,
	active_group_clicked: bool,
	new_group_clicked:    bool,
	select_tab_id:        u32,
	close_tab_id:         u32,
	new_tab_clicked:      bool,
	tab_overflow_clicked: bool,
	tab_menu_tab_id:      u32,
	tab_menu_pos:         [2]f32,
	group_menu_id:        u32,
	group_menu_pos:       [2]f32,
	// Drag-to-reorder results (M2)
	move_tab_id:          u32,
	move_tab_beside_id:   u32,
	move_tab_after:       bool,
	move_group_id:        u32,
	move_group_beside_id: u32,
	move_group_after:     bool,

	// Right: global zone
	bg_clicked:           bool,
	overview_clicked:     bool,

	// Popovers
	popup_toggle:         Overview_Target,
	popup_close:          Overview_Target,
	popup_new_clicked:    bool,
	popups_open_overview: bool,
	bg_open_overview:     bool,
	bg_peek_id:           u32,
	bg_peek_peer:         sess_feat.Registry_Text,
	bg_attach_id:         u32,
	bg_attach_peer:       sess_feat.Registry_Text,
	bg_kill_ids:          [TOP_BAR_MAX_BG_SELECT]u32,
	bg_kill_count:        int,
	popover_dismissed:    bool,
	popover_rect:         gui.Layout_Rect, // the open popover's panel

	// Layout geometry produced this frame
	left_pill_rect:       gui.Layout_Rect, // leftmost pill (traffic-light anchor)
	tab_strip_rect:       gui.Layout_Rect,
	left_end_x:           f32,             // right edge of the Tab Strip pill
	global_left_x:        f32,             // left edge of the Global separator
	visible_tab_ids:      [TOP_BAR_MAX_VISIBLE_TABS]u32,
	visible_tab_count:    int,
}

@(private = "file")
_tb_measure_w :: proc(ui: ^gui.Ui, text: string, size: f32) -> f32 {
	if ui != nil do return gui.measure_text(ui, text, size).x
	return f32(len(text)) * size * 0.6
}

@(private = "file")
_tb_tint_white :: proc "contextless" (c: gui.Color, amount: f32) -> gui.Color {
	a := clamp(amount, 0, 1)
	r := f32((u32(c) >> 24) & 0xFF)
	g := f32((u32(c) >> 16) & 0xFF)
	b := f32((u32(c) >> 8) & 0xFF)
	ch :: proc "contextless" (v, t: f32) -> u8 { return u8(clamp(v + (255 - v) * t, 0, 255) + 0.5) }
	return gui.rgba(ch(r, a), ch(g, a), ch(b, a), u8(u32(c) & 0xFF))
}

@(private = "file")
_tb_with_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(base * clamp(a, 0, 1) * 255 + 0.5))
}

@(private = "file")
_tb_group_urgent_status :: proc(tabs: ^tabs_feat.Tabs_Manager, mux: ^mux_feat.Multiplexer, group_id: u32) -> Overview_Status {
	if tabs == nil || mux == nil do return .None
	best := Overview_Status.None
	for &tab, i in tabs.entries {
		if tab.group_id != group_id do continue
		st := overview_tab_status(app_tab_facts(&tab, mux))
		if i == tabs.active_idx && st == .Unread do st = .None
		if st > best do best = st
	}
	return best
}

@(private = "file")
_tb_bg_summary :: proc(reg: ^sess_feat.Session_Registry) -> (count: int, urgent_status: Overview_Status, urgent_count: int) {
	if reg == nil do return 0, .None, 0
	count = len(reg.entries)
	if count == 0 do return 0, .None, 0
	for &e in reg.entries {
		st := overview_detached_status(&e)
		if st == .Needs_You || st == .Exited || st == .Failed {
			if st > urgent_status {
				urgent_status = st
				urgent_count = 1
			} else if st == urgent_status {
				urgent_count += 1
			}
		}
	}
	return
}

@(private = "file")
_tb_bg_urgent_text :: proc(buf: []u8, status: Overview_Status, n: int) -> (text: string, color: gui.Color) {
	if n <= 0 do return "", 0
	p := term_palette()
	#partial switch status {
	case .Failed:
		return fmt.bprintf(buf, "%d failed", n), term_color(p.danger)
	case .Needs_You:
		return fmt.bprintf(buf, "%d waiting", n), term_color(p.warning)
	case .Exited:
		return fmt.bprintf(buf, "%d exited", n), overview_status_color(.Exited)
	}
	return "", 0
}

// top_bar_global_zone_width measures the Ghost Flat Global Zone + its left separator + gap.
top_bar_global_zone_width :: proc(ui: ^gui.Ui, reg: ^sess_feat.Session_Registry) -> f32 {
	bg_count, urgent_st, urgent_n := _tb_bg_summary(reg)
	w := TB_GLOBAL_H // Overview 28x28 button
	if bg_count > 0 {
		cnt_buf: [16]u8
		cnt_str := strconv.write_int(cnt_buf[:], i64(bg_count), 10)
		bg_w := 2 * TB_GLOBAL_PAD_X + TB_GLOBAL_ICON + 5 + _tb_measure_w(ui, cnt_str, TB_GLOBAL_FONT)
		if urgent_n > 0 {
			urg_buf: [32]u8
			urg_str, _ := _tb_bg_urgent_text(urg_buf[:], urgent_st, urgent_n)
			if len(urg_str) > 0 {
				bg_w += 6 + TB_GROUP_DOT + 4 + _tb_measure_w(ui, urg_str, TB_TAB_STATUS_FONT)
			}
		}
		w += bg_w + TB_GLOBAL_GAP
	}
	// Left hairline separator (gap + 1px + gap)
	return TOP_BAR_GAP + 1 + TOP_BAR_GAP + w
}

@(private = "file")
_tb_lead_width :: proc "contextless" (props: Gui_Pill_Props, has_groups: bool) -> f32 {
	margin := max(f32(8.0), props.window_margin)
	if !props.is_fullscreen {
		return max(f32(0), props.traffic_clearance - margin) + 2 * PILL_GAP + DIVIDER_W
	}
	return PILL_PAD_L_BADGE if has_groups else TB_STRIP_PAD
}

@(private = "file")
_tb_draw_bg_icon :: proc(ui: ^gui.Ui, fg: gui.Color) {
	gui.node_open(ui, "tb_bg_ic", {width = gui.px(TB_GLOBAL_ICON), height = gui.px(TB_GLOBAL_ICON), shrink = 0}, {})
	u :: TB_GLOBAL_ICON_UNIT
	gui.node_open(ui, "tb_bg_top", {position = .Absolute, inset = {left = gui.px(1.5 * u), top = gui.px(2.0 * u)}, width = gui.px(10 * u), height = gui.px(3.5 * u)}, {
		border_color = fg,
		border_width = 1.15,
		radius       = 1.0,
	})
	gui.node_close(ui)
	gui.node_open(ui, "tb_bg_bot", {position = .Absolute, inset = {left = gui.px(1.5 * u), top = gui.px(7.5 * u)}, width = gui.px(10 * u), height = gui.px(3.5 * u)}, {
		border_color = _tb_with_alpha(fg, 0.65),
		border_width = 1.15,
		radius       = 1.0,
	})
	gui.node_close(ui)
	gui.node_close(ui)
}

@(private = "file")
_tb_draw_overview_icon :: proc(ui: ^gui.Ui, fg: gui.Color) {
	gui.node_open(ui, "tb_ov_ic", {width = gui.px(TB_GLOBAL_ICON), height = gui.px(TB_GLOBAL_ICON), shrink = 0}, {})
	coords := [4][2]f32{{1.5, 1.5}, {7.3, 1.5}, {1.5, 7.3}, {7.3, 7.3}}
	u :: TB_GLOBAL_ICON_UNIT
	for pt, idx in coords {
		gui.node_open(ui, "tb_ov_sq", {position = .Absolute, inset = {left = gui.px(pt[0] * u), top = gui.px(pt[1] * u)}, width = gui.px(4.2 * u), height = gui.px(4.2 * u)}, {
			border_color = fg,
			border_width = 1.15,
			radius       = 1.0,
		}, key = u64(idx + 1))
		gui.node_close(ui)
	}
	gui.node_close(ui)
}

// top_bar_build_global_zone draws the Ghost Flat Global Zone (hairline + BG button + Overview
// grid button) flush to window_w - margin, vertically centered with pill_y/pill_h.
@(private = "file")
_TB_Hover_Hint :: struct {
	text:   string, // static, or in buf
	anchor: gui.Layout_Rect,
	buf:    [TB_TAB_HINT_TITLE_BYTES + 32]u8,
}

// A longer title is cut in the hover hint.
@(private = "file")
TB_TAB_HINT_TITLE_BYTES :: 120

@(private = "file")
_tb_record_hint :: proc(ui: ^gui.Ui, hint: ^_TB_Hover_Hint, n: u32, text: string) {
	if hint == nil || len(hint.text) > 0 || len(text) == 0 do return
	if r, ok := gui.node_rect(ui, n); ok {
		hint.text = text
		hint.anchor = r
	}
}

// _tb_record_tab_hint shows a tab's whole title and the id termctl knows its session by.
@(private = "file")
_tb_record_tab_hint :: proc(ui: ^gui.Ui, hint: ^_TB_Hover_Hint, n: u32, title: string, session_id: u32) {
	if hint == nil || len(hint.text) > 0 do return
	cut := len(title)
	if cut > TB_TAB_HINT_TITLE_BYTES {
		cut = TB_TAB_HINT_TITLE_BYTES
		for cut > 0 && (title[cut] & 0xC0) == 0x80 do cut -= 1
	}
	ellipsis := "…" if cut < len(title) else ""
	text := fmt.bprintf(hint.buf[:], "%s%s", title[:cut], ellipsis)
	if session_id != 0 do text = fmt.bprintf(hint.buf[:], "%s%s · session %d", title[:cut], ellipsis, session_id)
	_tb_record_hint(ui, hint, n, text)
}

@(private = "file")
_tb_draw_hover_hint :: proc(ui: ^gui.Ui, hint: ^_TB_Hover_Hint, screen_w, opacity: f32) {
	if ui == nil || len(hint.text) == 0 || hint.anchor.w <= 0 do return
	p := term_palette()
	hint_h :: TOP_BAR_HINT_H
	hint_font :: TOP_BAR_META_FONT
	hint_w := _tb_measure_w(ui, hint.text, hint_font) + 20
	x := clamp(hint.anchor.x + hint.anchor.w * 0.5 - hint_w * 0.5, f32(8), max(f32(8), screen_w - 8 - hint_w))
	y := hint.anchor.y + hint.anchor.h + 6
	gui.node_open(ui, "tb_hover_hint", {
		position    = .Absolute,
		inset       = {left = gui.px(x), top = gui.px(y)},
		width       = gui.px(hint_w),
		height      = gui.px(hint_h),
		justify     = .Center,
		align_items = .Center,
	}, {
		bg            = term_color(p.panel_bg | 0xFF),
		top_highlight = term_color(p.top_highlight),
		border_color  = term_color(p.border_strong),
		border_width  = 1,
		radius        = hint_h * 0.5,
		shadow        = term_shadow(p.shadow_sm),
		opacity       = clamp(opacity, f32(0), f32(1)),
	})
	gui.node_open(ui, "tb_hover_hint_txt", {shrink = 0}, {
		text_color  = term_color(p.text),
		font_size   = hint_font,
		font_weight = .Medium,
	}, hint.text)
	gui.node_close(ui)
	gui.node_close(ui)
}

top_bar_build_global_zone :: proc(
	ui: ^gui.Ui,
	reg: ^sess_feat.Session_Registry,
	window_w, margin, pill_y, pill_h, opacity: f32,
	bg_popover_open, overview_shown: bool,
	res: ^Top_Bar_Result,
	hint: ^_TB_Hover_Hint = nil,
) {
	if ui == nil do return
	p := term_palette()
	bg_count, urgent_st, urgent_n := _tb_bg_summary(reg)
	zone_w := top_bar_global_zone_width(ui, reg)
	left_x := window_w - margin - zone_w
	res.global_left_x = left_x

	y := pill_y + (pill_h - TB_GLOBAL_H) * 0.5
	style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(left_x), top = gui.px(y)},
		width       = gui.px(zone_w),
		height      = gui.px(TB_GLOBAL_H),
		direction   = .Row,
		align_items = .Center,
	}
	gui.node_open(ui, "top_bar_global", style, {opacity = clamp(opacity, f32(0), f32(1))})
	defer gui.node_close(ui)

	// 1x16px vertical hairline separating workspace pills from global controls.
	gui.node_open(ui, "top_bar_global_sep", {
		width  = gui.px(1),
		height = gui.px(TB_GLOBAL_SEP_H),
		shrink = 0,
		margin = {left = gui.px(TOP_BAR_GAP), right = gui.px(TOP_BAR_GAP)},
	}, {bg = term_color(p.divider)})
	gui.node_close(ui)

	if bg_count > 0 {
		btn_style := gui.Style {
			height      = gui.px(TB_GLOBAL_H),
			shrink      = 0,
			padding     = {left = gui.px(TB_GLOBAL_PAD_X), right = gui.px(TB_GLOBAL_PAD_X)},
			margin      = {right = gui.px(TB_GLOBAL_GAP)},
			direction   = .Row,
			align_items = .Center,
			column_gap  = gui.px(5),
		}
		n := gui.node_open(ui, "top_bar_bg_btn", btn_style, {}, key = 0x5442_4247)
		r := gui.response(ui, n)
		active_hl := .Hovered in r || bg_popover_open
		fg := term_color(p.text if active_hl else p.text_muted)
		gui.node_set_visual(ui, n, {
			bg     = term_color(p.row_hover) if active_hl else 0,
			radius = TB_GLOBAL_RADIUS,
			cursor = .Pointer,
			flags  = {.Hit},
		})
		_tb_draw_bg_icon(ui, fg)
		cnt_buf: [16]u8
		cnt_str := strconv.write_int(cnt_buf[:], i64(bg_count), 10)
		gui.node_open(ui, "tb_bg_cnt", {shrink = 0}, {text_color = fg, font_size = TB_GLOBAL_FONT, font_weight = .Semi_Bold}, cnt_str)
		gui.node_close(ui)

		if urgent_n > 0 {
			urg_buf: [32]u8
			urg_str, urg_col := _tb_bg_urgent_text(urg_buf[:], urgent_st, urgent_n)
			if len(urg_str) > 0 {
				gui.node_open(ui, "tb_bg_udot", {width = gui.px(TB_GROUP_DOT), height = gui.px(TB_GROUP_DOT), shrink = 0, margin = {left = gui.px(1)}}, {bg = urg_col, radius = TB_GROUP_DOT * 0.5})
				gui.node_close(ui)
				gui.node_open(ui, "tb_bg_utxt", {shrink = 0}, {text_color = urg_col, font_size = TB_TAB_STATUS_FONT, font_weight = .Semi_Bold}, urg_str)
				gui.node_close(ui)
			}
		}
		gui.node_close(ui)
		if .Hovered in r && !bg_popover_open do _tb_record_hint(ui, hint, n, "Background Sessions")
		if .Clicked in r do res.bg_clicked = true
	}

	ov_style := gui.Style {
		width       = gui.px(TB_GLOBAL_H),
		height      = gui.px(TB_GLOBAL_H),
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
	}
	ov_n := gui.node_open(ui, "top_bar_overview_btn", ov_style, {}, key = 0x5442_4F56)
	ov_r := gui.response(ui, ov_n)
	ov_hl := .Hovered in ov_r || overview_shown
	ov_fg := term_color(p.accent if overview_shown else (p.text if ov_hl else p.text_muted))
	gui.node_set_visual(ui, ov_n, {
		bg     = term_color(p.row_hover) if ov_hl else 0,
		radius = TB_GLOBAL_RADIUS,
		cursor = .Pointer,
		flags  = {.Hit},
	})
	_tb_draw_overview_icon(ui, ov_fg)
	gui.node_close(ui)
	if .Hovered in ov_r do _tb_record_hint(ui, hint, ov_n, "Close Overview" if overview_shown else "Overview")
	if .Clicked in ov_r do res.overview_clicked = true
}

@(private = "file")
_tb_wheel_step :: proc "contextless" (d: [2]f32) -> f32 {
	return d.x if abs(d.x) > abs(d.y) else d.y
}

@(private = "file")
_tb_overflow_badge_w :: proc(ui: ^gui.Ui, hidden: int) -> f32 {
	buf: [16]u8
	txt := fmt.bprintf(buf[:], "+%d", max(1, hidden))
	return max(TB_OVERFLOW_H, _tb_measure_w(ui, txt, TB_OVERFLOW_FONT) + 2 * TB_OVERFLOW_PAD_X)
}

@(private = "file")
_tb_build_overflow_badge :: proc(ui: ^gui.Ui, hidden: int, opacity: f32, key: u64, hint: ^_TB_Hover_Hint = nil, hint_label: string = "") -> (clicked: bool) {
	p := term_palette()
	buf: [16]u8
	txt := fmt.bprintf(buf[:], "+%d", max(1, hidden))
	bw := max(TB_OVERFLOW_H, _tb_measure_w(ui, txt, TB_OVERFLOW_FONT) + 2 * TB_OVERFLOW_PAD_X)
	n := gui.node_open(ui, "tb_overflow", {
		width       = gui.px(bw),
		height      = gui.px(TB_OVERFLOW_H),
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
	}, {}, key = key)
	r := gui.response(ui, n)
	gui.node_set_visual(ui, n, {
		bg      = term_color(p.surface_hover if .Hovered in r else p.surface_raised),
		radius  = TB_OVERFLOW_H * 0.5,
		cursor  = .Pointer,
		flags   = {.Hit},
		opacity = opacity,
	})
	gui.node_open(ui, "tb_overflow_t", {shrink = 0}, {
		text_color  = term_color(p.text),
		font_size   = TB_OVERFLOW_FONT,
		font_weight = .Bold,
	}, txt)
	gui.node_close(ui)
	gui.node_close(ui)
	if .Hovered in r && len(hint_label) > 0 do _tb_record_hint(ui, hint, n, hint_label)
	return .Clicked in r
}

@(private = "file")
_Group_Item_View :: struct {
	is_general: bool,
	group_idx:  int,
	group_id:   u32,
	active:     bool,
	x, w:       f32,
}

@(private = "file")
_tb_group_item_w :: proc(ui: ^gui.Ui, name: string) -> f32 {
	return 2 * TB_GROUP_PAD_X + TB_GROUP_DOT + TB_GROUP_GAP + min(_tb_measure_w(ui, name, TB_GROUP_FONT), TB_GROUP_NAME_MAX)
}

// _tb_group_item_open opens one item of the Group Switcher with its color dot and name; the
// active one's fill is an Active_Slide behind the items. The caller adds what follows the name
// and closes the node.
@(private = "file")
_tb_group_item_open :: proc(ui: ^gui.Ui, key: u64, name: string, color: gui.Color, active: bool, opacity: f32) -> (node: u32, resp: gui.Response) {
	p := term_palette()
	node = gui.node_open(ui, "tb_grp_btn", {
		height      = gui.px(TB_GROUP_BTN_H),
		shrink      = 0,
		padding     = {left = gui.px(TB_GROUP_PAD_X), right = gui.px(TB_GROUP_PAD_X)},
		align_items = .Center,
		column_gap  = gui.px(TB_GROUP_GAP),
	}, {}, key = key)
	resp = gui.response(ui, node)
	hovered := .Hovered in resp
	vis := gui.Visual {
		radius  = TB_GROUP_BTN_H * 0.5,
		cursor  = .Pointer,
		flags   = {.Hit},
		opacity = opacity,
	}
	if hovered do vis.bg = _tb_with_alpha(color, TB_GROUP_FILL_HOVER) if active else term_color(p.pill_hover)
	gui.node_set_visual(ui, node, vis)
	gui.node_open(ui, "tb_grp_dot", {width = gui.px(TB_GROUP_DOT), height = gui.px(TB_GROUP_DOT), shrink = 0}, {bg = color, radius = TB_GROUP_DOT * 0.5})
	gui.node_close(ui)
	trunc_buf: [128]u8
	gui.node_open(ui, "tb_grp_lbl", {shrink = 0, max_width = gui.px(TB_GROUP_NAME_MAX)}, {
		text_color  = term_color(p.text if (active || hovered) else p.text_muted),
		font_size   = TB_GROUP_FONT,
		font_weight = .Semi_Bold,
		flags       = {.Clip},
	}, _tb_truncate_text(ui, name, TB_GROUP_FONT, TB_GROUP_NAME_MAX, trunc_buf[:]))
	gui.node_close(ui)
	return
}

@(private = "file")
_tb_build_group_pill :: proc(
	ui: ^gui.Ui,
	props: Gui_Pill_Props,
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	scroll: ^Top_Bar_Scroll_State,
	active_group_id: u32,
	ungrouped_count: int,
	margin, pill_y, pill_h, max_w: f32,
	pointer_pos: [2]f32,
	res: ^Top_Bar_Result,
	hint: ^_TB_Hover_Hint = nil,
) -> gui.Layout_Rect {
	p := term_palette()
	lead_w := _tb_lead_width(props, true)
	content_op := UNFOCUSED_OPACITY if props.dimmed else f32(1)

	entries: [TOP_BAR_MAX_GROUPS]_Group_Item_View
	n := 0
	active_pos := -1
	content_w: f32 = 0
	show_general := len(tabs.groups) == 0 || ungrouped_count > 0
	if show_general && n < len(entries) {
		gw := _tb_group_item_w(ui, TB_GENERAL_LABEL)
		if active_group_id != 0 && ungrouped_count > 0 {
			cnt_buf: [16]u8
			cnt_str := strconv.write_int(cnt_buf[:], i64(ungrouped_count), 10)
			gw += TB_GROUP_GAP + _tb_measure_w(ui, cnt_str, TB_GROUP_COUNT_FONT)
			st := _tb_group_urgent_status(tabs, mux, 0)
			if st == .Failed || st == .Needs_You do gw += TB_GROUP_GAP + TB_GROUP_DOT
		}
		entries[n] = {is_general = true, group_id = 0, active = active_group_id == 0, x = content_w, w = gw}
		if entries[n].active do active_pos = n
		content_w += gw
		n += 1
	}

	for &g, i in tabs.groups {
		if n >= len(entries) do break
		if n > 0 do content_w += 4
		is_act := g.id == active_group_id
		w := _tb_group_item_w(ui, tabs_feat.group_name(&g))
		if !is_act {
			st := _tb_group_urgent_status(tabs, mux, g.id)
			if st == .Failed || st == .Needs_You do w += TB_GROUP_GAP + TB_GROUP_DOT
		}
		entries[n] = {group_idx = i, group_id = g.id, active = is_act, x = content_w, w = w}
		if is_act do active_pos = n
		content_w += w
		n += 1
	}

	// Determine whether groups fit or need horizontal scroll + "+N" overflow badge.
	pinned_add_w := TB_GROUP_BTN_H + 4
	right_pad :: f32(4)
	full_pill_w := lead_w + content_w + pinned_add_w + right_pad
	cap_w := max(lead_w + 88, max_w)
	overflow := full_pill_w > cap_w + 0.5
	badge_reserve := (_tb_overflow_badge_w(ui, n) + 8) if overflow else f32(0)
	vp_w := content_w if !overflow else max(f32(48), cap_w - lead_w - badge_reserve - pinned_add_w - right_pad)
	pill_w := full_pill_w if !overflow else cap_w
	max_scroll := max(f32(0), content_w - vp_w)

	scroll_x: f32 = 0
	if scroll != nil {
		act_w := entries[active_pos].w if active_pos >= 0 else f32(0)
		if !overflow {
			scroll.group_scroll_x = 0
		} else {
			scroll.group_scroll_x = clamp(scroll.group_scroll_x, 0, max_scroll)
			need_reveal := active_group_id != scroll.last_active_group_id ||
				act_w > scroll.last_active_group_w + 0.5 ||
				(scroll.last_group_vp_w > 0 && vp_w < scroll.last_group_vp_w - 0.5)
			if need_reveal && active_pos >= 0 {
				act := entries[active_pos]
				if act.x < scroll.group_scroll_x {
					scroll.group_scroll_x = act.x
				} else if act.x + act.w > scroll.group_scroll_x + vp_w {
					scroll.group_scroll_x = act.x + act.w - vp_w
				}
				scroll.group_scroll_x = clamp(scroll.group_scroll_x, 0, max_scroll)
			}
		}
		scroll.last_active_group_id = active_group_id
		scroll.last_active_group_w = act_w
		scroll.last_group_vp_w = vp_w
		scroll_x = scroll.group_scroll_x
	}

	rect := gui.Layout_Rect{margin, pill_y, pill_w, pill_h}
	style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(rect.x), top = gui.px(rect.y)},
		width       = gui.px(rect.w),
		height      = gui.px(rect.h),
		direction   = .Row,
		align_items = .Center,
		padding     = {left = gui.px(lead_w), right = gui.px(right_pad)},
		column_gap  = gui.px(4),
	}
	vis := gui.Visual {
		bg            = term_color(p.surface_pill),
		top_highlight = term_color(p.top_highlight),
		bottom_shade  = term_color(p.bottom_shade),
		border_color  = term_color(p.border),
		border_width  = 1,
		radius        = pill_h * 0.5,
		shadow        = term_shadow(p.shadow_md),
		flags         = {.Hit, .Clip},
		opacity       = clamp(props.alpha, f32(0), f32(1)),
	}
	gui.node_open(ui, "top_bar_groups_pill", style, vis, key = 0x5442_4750)
	defer gui.node_close(ui)

	if !props.is_fullscreen {
		div_x := lead_w - PILL_GAP - DIVIDER_W
		gui.node_open(ui, "tb_grp_div", {
			position = .Absolute,
			inset    = {left = gui.px(div_x), top = gui.px((pill_h - DIVIDER_H) * 0.5)},
			width    = gui.px(DIVIDER_W),
			height   = gui.px(DIVIDER_H),
		}, {bg = term_color(p.divider)})
		gui.node_close(ui)
	}

	// Scrollable viewport between traffic lights and pinned "+N" / "+" controls.
	vp_n := gui.node_open(ui, "tb_grp_vp", {
		width    = gui.px(vp_w),
		height   = gui.px(pill_h),
		shrink   = 0,
		overflow = {.Hidden, .Hidden},
	}, {flags = {.Hit, .Clip}}, key = 0x5442_4756)
	if scroll != nil && max_scroll > 0.5 {
		step := _tb_wheel_step(gui.scroll_delta(ui, vp_n))
		if step != 0 {
			scroll.group_scroll_x = clamp(scroll.group_scroll_x + step, 0, max_scroll)
			scroll_x = scroll.group_scroll_x
		}
	}

	gui.node_open(ui, "tb_grp_track", {
		position    = .Absolute,
		inset       = {left = gui.px(-scroll_x), top = gui.px(0)},
		width       = gui.px(content_w),
		height      = gui.px(pill_h),
		direction   = .Row,
		align_items = .Center,
		column_gap  = gui.px(4),
	}, {})

	hidden_count := 0
	// Track drag-to-reorder for named groups in Pill 1.
	group_dragging := scroll != nil && scroll.drag_kind == .Group && scroll.drag_id != 0
	if group_dragging {
		if !gui.mouse_down(ui) {
			if scroll.drag_active {
				// Resolve drop target among named groups by pointer_pos.x.
				vp_left := rect.x + lead_w
				local_x := pointer_pos.x - vp_left + scroll_x
				best_beside: u32 = 0
				best_after := false
				for k in 0 ..< n {
					ent := &entries[k]
					if ent.is_general do continue
					g := &tabs.groups[ent.group_idx]
					if g.id == scroll.drag_id do continue
					mid := ent.x + ent.w * 0.5
					if local_x < mid {
						best_beside = g.id
						best_after = false
						break
					}
					best_beside = g.id
					best_after = true
				}
				if best_beside != 0 {
					res.move_group_id = scroll.drag_id
					res.move_group_beside_id = best_beside
					res.move_group_after = best_after
				}
			}
			scroll.drag_kind = .None
			scroll.drag_id = 0
			scroll.drag_active = false
			group_dragging = false
		} else if abs(pointer_pos.x - scroll.drag_press_x) >= 6 {
			scroll.drag_active = true
		}
	}

	if scroll != nil && active_pos >= 0 {
		act := &entries[active_pos]
		color := term_color(p.text_muted) if act.is_general else gui_pill_rgba_f32(tabs.groups[act.group_idx].color)
		dragged := group_dragging && scroll.drag_active && scroll.drag_id == act.group_id
		slide := &scroll.group_slide
		active_slide_step(slide, ui, 0, act.group_id, act.x, act.w, color)
		active_slide_node(slide, ui, pill_h, TB_GROUP_BTN_H, {
			bg           = _tb_with_alpha(slide.color, TB_GROUP_FILL),
			border_color = _tb_with_alpha(slide.color, TB_GROUP_RIM),
			border_width = 1,
			opacity      = content_op * (0.45 if dragged else 1),
		})
	}

	for k in 0 ..< n {
		ent := &entries[k]
		if overflow && (ent.x < scroll_x - 2 || ent.x + ent.w > scroll_x + vp_w + 2) {
			hidden_count += 1
		}
		if ent.is_general {
			is_act := ent.active
			btn_n, br := _tb_group_item_open(ui, 0x5442_4F54, TB_GENERAL_LABEL, term_color(p.text_muted), is_act, content_op)
			if !is_act && ungrouped_count > 0 {
				cnt_buf: [16]u8
				cnt_str := strconv.write_int(cnt_buf[:], i64(ungrouped_count), 10)
				gui.node_open(ui, "tb_gen_cnt", {shrink = 0}, {
					text_color  = term_color(p.text_faint),
					font_size   = TB_GROUP_COUNT_FONT,
					font_weight = .Medium,
				}, cnt_str)
				gui.node_close(ui)
				st := _tb_group_urgent_status(tabs, mux, 0)
				if st == .Failed || st == .Needs_You {
					scol := term_color(p.danger if st == .Failed else p.warning)
					gui.node_open(ui, "tb_gen_sdot", {width = gui.px(TB_GROUP_DOT), height = gui.px(TB_GROUP_DOT), shrink = 0}, {bg = scol, radius = TB_GROUP_DOT * 0.5})
					gui.node_close(ui)
				}
			}
			gui.node_close(ui)
			if .Hovered in br do _tb_record_hint(ui, hint, btn_n, "General group (ungrouped tabs)")
			if .Clicked in br {
				if is_act do res.active_group_clicked = true
				else do res.select_ungrouped = true
			}
			continue
		}

		g := &tabs.groups[ent.group_idx]
		name := tabs_feat.group_name(g)
		gcol := gui_pill_rgba_f32(g.color)
		is_dragged := group_dragging && scroll.drag_active && scroll.drag_id == g.id
		grp_op := content_op * (0.45 if is_dragged else 1.0)
		_, br := _tb_group_item_open(ui, u64(g.id), name, gcol, ent.active, grp_op)
		st := Overview_Status.None if ent.active else _tb_group_urgent_status(tabs, mux, g.id)
		if st == .Failed || st == .Needs_You {
			scol := term_color(p.danger if st == .Failed else p.warning)
			gui.node_open(ui, "tb_grp_sdot", {width = gui.px(TB_GROUP_DOT), height = gui.px(TB_GROUP_DOT), shrink = 0}, {bg = scol, radius = TB_GROUP_DOT * 0.5})
			gui.node_close(ui)
		}
		gui.node_close(ui)
		if scroll != nil && .Pressed in br && gui.mouse_pressed(ui) && len(tabs.groups) > 1 {
			scroll.drag_kind = .Group
			scroll.drag_id = g.id
			scroll.drag_press_x = pointer_pos.x
			scroll.drag_active = false
		}
		if .Clicked in br && !is_dragged {
			if ent.active do res.active_group_clicked = true
			else do res.select_group_id = g.id
		}
		if .Right_Clicked in br {
			res.group_menu_id = g.id
			res.group_menu_pos = pointer_pos
		}
	}
	if group_dragging && scroll.drag_active {
		vp_left := rect.x + lead_w
		ind_x := clamp(pointer_pos.x - vp_left + scroll_x, f32(0), max(f32(0), content_w - 2))
		gui.node_open(ui, "tb_grp_drop_ind", {
			position = .Absolute,
			inset    = {left = gui.px(ind_x), top = gui.px((pill_h - TB_GROUP_BTN_H) * 0.5)},
			width    = gui.px(2),
			height   = gui.px(TB_GROUP_BTN_H),
		}, {bg = term_color(p.accent), radius = 1})
		gui.node_close(ui)
	}
	gui.node_close(ui) // tb_grp_track
	gui.node_close(ui) // tb_grp_vp

	if overflow {
		if _tb_build_overflow_badge(ui, max(1, hidden_count), content_op, 0x5442_474F, hint, "Show all groups") {
			res.active_group_clicked = true
		}
	}

	// Trailing "+" New Group button — always pinned on the right edge of Pill 1.
	ng_n := gui.node_open(ui, "tb_new_group", {
		width       = gui.px(TB_GROUP_BTN_H),
		height      = gui.px(TB_GROUP_BTN_H),
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
	}, {}, key = 0x5442_4E47)
	ng_r := gui.response(ui, ng_n)
	ng_hov := .Hovered in ng_r
	gui.node_set_visual(ui, ng_n, {
		bg      = term_color(p.pill_hover) if ng_hov else 0,
		radius  = TB_GROUP_BTN_H * 0.5,
		cursor  = .Pointer,
		flags   = {.Hit},
		opacity = content_op,
	})
	gui.node_open(ui, "tb_new_group_txt", {shrink = 0}, {
		text_color  = term_color(p.text if ng_hov else p.text_muted),
		font_size   = TB_NEW_TAB_FONT,
		font_weight = .Medium,
	}, "+")
	gui.node_close(ui)
	gui.node_close(ui)
	if ng_hov do _tb_record_hint(ui, hint, ng_n, "New Group")
	if .Clicked in ng_r do res.new_group_clicked = true

	return rect
}

// _tb_tab_letter is the avatar letter of a program without an icon, "" for a shell or nothing.
@(private = "file")
_tb_tab_letter :: proc(sess: ^sess_feat.Terminal_Session, buf: ^[utf8.UTF_MAX]u8) -> string {
	if sess == nil do return ""
	if app := extension.program_status_app(&sess.program_status); app != "" do return avatar_letter(buf, app)
	proc_buf: [128]u8
	name := hl.clean_process_name(hl.session_foreground_process(sess, proc_buf[:]))
	if name == hl.LOGIN_PROCESS || hl.is_shell_process(name) do return ""
	return avatar_letter(buf, name)
}

// _tb_draw_tab_icon draws what runs in sess: its program icon, the program's letter without
// one, or the prompt icon for a shell.
@(private = "file")
_tb_draw_tab_icon :: proc(ui: ^gui.Ui, icons: ^Program_Icon_Store, sess: ^sess_feat.Terminal_Session, active: bool) {
	style := gui.Style {
		width       = gui.px(TB_TAB_ICON),
		height      = gui.px(TB_TAB_ICON),
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
	}
	letter_buf: [utf8.UTF_MAX]u8
	letter := ""
	ref := program_icon_ref(icons, sess)
	if ref.key == 0 {
		letter = _tb_tab_letter(sess, &letter_buf)
		if letter == "" do ref = program_icon_builtin_ref(icons, .Shell)
	}
	if ref.key != 0 {
		gui.node_open(ui, "tb_tab_ic", style, {image = ref, radius = gui_widgets.icon_radius(TB_TAB_ICON)})
		gui.node_close(ui)
		return
	}
	p := term_palette()
	if letter != "" {
		bg := term_color(p.popup_avatars[int(letter[0]) % len(p.popup_avatars)])
		gui.node_open(ui, "tb_tab_av", style, {bg = bg, radius = TB_TAB_ICON_RADIUS})
		gui.node_open(ui, "tb_tab_lt", {shrink = 0}, {text_color = term_color(p.text_on_accent), font_size = TB_TAB_ICON_FONT, font_weight = .Bold}, letter)
		gui.node_close(ui)
		gui.node_close(ui)
		return
	}
	// A shell while pictures cannot be drawn.
	fg := term_color(p.text if active else p.text_muted)
	gui.node_open(ui, "tb_tab_sh", style, {border_color = fg, border_width = 1.2, radius = TB_TAB_ICON_RADIUS})
	gui.node_open(ui, "tb_tab_sh_t", {shrink = 0}, {text_color = fg, font_size = TB_TAB_ICON_FONT, font_weight = .Bold}, ">")
	gui.node_close(ui)
	gui.node_close(ui)
}

@(private = "file")
_Tab_Item_View :: struct {
	tab_idx:     int,
	tab_id:      u32,
	session:     ^sess_feat.Terminal_Session, // in the tab's active pane; nil without one
	title:       string,
	active:      bool,
	status:      Overview_Status,
	progress:    u8,
	has_pct:     bool,
	natural_w:   f32,
	x, w:        f32,
}

// _tb_tab_status is the status a tab shows in the strip. What waits for the person shows on tabs
// out of sight only, as the active tab is on screen; the spinner (.Running) shows on any tab
// whose program is at work.
@(private = "file")
_tb_tab_status :: proc(facts: Tab_Facts, active: bool) -> Overview_Status {
	st := overview_tab_status(facts)
	if !active && st >= .Unread do return st
	return .Running if facts.working else .None
}

@(private = "file")
_tb_tab_status_width :: proc(ui: ^gui.Ui, st: Overview_Status, has_pct: bool, pct: u8) -> f32 {
	#partial switch st {
	case .Failed:
		return TB_TAB_GAP + TB_GROUP_DOT + 4 + _tb_measure_w(ui, "failed", TB_TAB_STATUS_FONT)
	case .Needs_You:
		return TB_TAB_GAP + TB_GROUP_DOT + 4 + _tb_measure_w(ui, "needs you", TB_TAB_STATUS_FONT)
	case .Unread:
		return TB_TAB_GAP + TB_GROUP_DOT
	case .Running:
		w := TB_TAB_GAP + TB_RING_SIZE
		if has_pct {
			buf: [8]u8
			s := fmt.bprintf(buf[:], "%d%%", pct)
			w += 4 + _tb_measure_w(ui, s, TB_TAB_STATUS_FONT)
		}
		return w
	}
	return 0
}

@(private = "file")
_tb_rect_contains :: #force_inline proc "contextless" (r: gui.Layout_Rect, p: [2]f32) -> bool {
	return p.x >= r.x && p.x < r.x + r.w && p.y >= r.y && p.y < r.y + r.h
}

// _Tab_Items are the tabs of the active group, measured but not yet placed.
@(private = "file")
_Tab_Items :: struct {
	views:      [TOP_BAR_MAX_VISIBLE_TABS]_Tab_Item_View,
	count:      int,
	active_pos: int, // -1 without the active tab
	natural_w:  f32, // of all tabs side by side, with the gaps
}

// The strip without its tabs: padding and the pinned "+".
@(private = "file")
TB_STRIP_CHROME_W :: 2 * TB_STRIP_PAD + TB_NEW_TAB_SIZE + 2

@(private = "file")
_tb_collect_tabs :: proc(
	ui: ^gui.Ui,
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	clients: ^client_feat.Client_Set,
	active_group_id: u32,
	list: ^_Tab_Items,
) {
	list.count, list.active_pos, list.natural_w = 0, -1, 0
	for &tab, i in tabs.entries {
		if tab.group_id != active_group_id do continue
		if list.count >= len(list.views) do break
		facts := app_tab_facts(&tab, mux)
		is_act := i == tabs.active_idx
		st := _tb_tab_status(facts, is_act)
		title := tab_peer_display_title(tabs, mux, clients, i)
		if len(title) == 0 do title = "Shell"
		has_pct := st == .Running && facts.progress.state == .Normal
		title_w := _tb_measure_w(ui, title, TB_TAB_FONT)
		st_w := _tb_tab_status_width(ui, st, has_pct, facts.progress.value)
		close_room := (TB_TAB_CLOSE_SIZE + TB_TAB_GAP) if len(tabs.entries) > 1 else f32(0)
		nat_w := clamp(2 * TB_TAB_PAD_X + TB_TAB_ICON + TB_TAB_GAP + title_w + st_w + close_room, TB_TAB_MIN_W, TB_TAB_MAX_W)
		list.views[list.count] = {
			tab_idx   = i,
			tab_id    = tab.id,
			session   = tab_session(mux, &tab),
			title     = title,
			active    = is_act,
			status    = st,
			progress  = facts.progress.value,
			has_pct   = has_pct,
			natural_w = nat_w,
		}
		if is_act do list.active_pos = list.count
		if list.count > 0 do list.natural_w += 2
		list.natural_w += nat_w
		list.count += 1
	}
}

@(private = "file")
_tb_build_tab_strip :: proc(
	ui: ^gui.Ui,
	props: Gui_Pill_Props,
	tabs: ^tabs_feat.Tabs_Manager,
	list: ^_Tab_Items,
	clients: ^client_feat.Client_Set,
	icons: ^Program_Icon_Store,
	scroll: ^Top_Bar_Scroll_State,
	strip_x, pill_y, pill_h, budget_w: f32,
	pointer_pos: [2]f32,
	overview_shown: bool,
	res: ^Top_Bar_Result,
	hint: ^_TB_Hover_Hint = nil,
) -> gui.Layout_Rect {
	p := term_palette()
	content_op := UNFOCUSED_OPACITY if props.dimmed else f32(1)
	items := list.views[:list.count]
	n := list.count
	active_pos := list.active_pos
	active_tab_id := items[active_pos].tab_id if active_pos >= 0 else u32(0)

	chrome_base := TB_STRIP_CHROME_W
	avail_no_badge := max(TB_TAB_MIN_W, budget_w - chrome_base)

	gaps_w := f32(max(0, n - 1)) * 2
	shrink_total := f32(n) * TB_TAB_SHRINK_MIN + gaps_w

	overflow := false
	per_tab_cap := TB_TAB_MAX_W
	if list.natural_w <= avail_no_badge {
		// All tabs fit at natural width.
	} else if shrink_total <= avail_no_badge && n > 0 {
		// Fit cleanly by trimming long titles slightly before switching to horizontal scroll.
		per_tab_cap = max(TB_TAB_SHRINK_MIN, (avail_no_badge - gaps_w) / f32(n))
	} else if n > 0 {
		overflow = true
		per_tab_cap = TB_TAB_SCROLL_CAP
	}

	content_w: f32 = 0
	for k in 0 ..< n {
		if k > 0 do content_w += 2
		w := min(items[k].natural_w, per_tab_cap)
		items[k].x = content_w
		items[k].w = w
		content_w += w
	}

	badge_reserve := (_tb_overflow_badge_w(ui, n) + 8) if overflow else f32(0)
	vp_w := content_w if !overflow else max(f32(48), budget_w - chrome_base - badge_reserve)
	strip_w := min(budget_w, chrome_base + content_w) if !overflow else budget_w
	max_scroll := max(f32(0), content_w - vp_w)

	scroll_x: f32 = 0
	if scroll != nil {
		act_w := items[active_pos].w if active_pos >= 0 else f32(0)
		if !overflow {
			scroll.tab_scroll_x = 0
		} else {
			scroll.tab_scroll_x = clamp(scroll.tab_scroll_x, 0, max_scroll)
			need_reveal := active_tab_id != scroll.last_active_tab_id ||
				act_w > scroll.last_active_tab_w + 0.5 ||
				(scroll.last_tab_vp_w > 0 && vp_w < scroll.last_tab_vp_w - 0.5)
			if need_reveal && active_pos >= 0 {
				act := items[active_pos]
				if act.x < scroll.tab_scroll_x {
					scroll.tab_scroll_x = act.x
				} else if act.x + act.w > scroll.tab_scroll_x + vp_w {
					scroll.tab_scroll_x = act.x + act.w - vp_w
				}
				scroll.tab_scroll_x = clamp(scroll.tab_scroll_x, 0, max_scroll)
			}
		}
		scroll.last_active_tab_id = active_tab_id
		scroll.last_active_tab_w = act_w
		scroll.last_tab_vp_w = vp_w
		scroll_x = scroll.tab_scroll_x
	}

	rect := gui.Layout_Rect{strip_x, pill_y, strip_w, pill_h}
	style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(rect.x), top = gui.px(rect.y)},
		width       = gui.px(rect.w),
		height      = gui.px(rect.h),
		direction   = .Row,
		align_items = .Center,
		padding     = {left = gui.px(TB_STRIP_PAD), right = gui.px(TB_STRIP_PAD)},
		column_gap  = gui.px(2),
	}
	vis := gui.Visual {
		bg            = term_color(p.surface_pill),
		top_highlight = term_color(p.top_highlight),
		bottom_shade  = term_color(p.bottom_shade),
		border_color  = term_color(p.border),
		border_width  = 1,
		radius        = pill_h * 0.5,
		shadow        = term_shadow(p.shadow_md),
		flags         = {.Hit, .Clip},
		opacity       = clamp(props.alpha, f32(0), f32(1)),
	}
	gui.node_open(ui, "top_bar_tab_strip", style, vis, key = 0x5442_5453)
	defer gui.node_close(ui)

	// Scrollable tab viewport between left padding and pinned "+N" / "+" controls.
	vp_n := gui.node_open(ui, "tb_tab_vp", {
		width    = gui.px(vp_w),
		height   = gui.px(pill_h),
		shrink   = 0,
		overflow = {.Hidden, .Hidden},
	}, {flags = {.Hit, .Clip}}, key = 0x5442_5456)
	if scroll != nil && max_scroll > 0.5 {
		step := _tb_wheel_step(gui.scroll_delta(ui, vp_n))
		if step != 0 {
			scroll.tab_scroll_x = clamp(scroll.tab_scroll_x + step, 0, max_scroll)
			scroll_x = scroll.tab_scroll_x
		}
	}

	gui.node_open(ui, "tb_tab_track", {
		position    = .Absolute,
		inset       = {left = gui.px(-scroll_x), top = gui.px(0)},
		width       = gui.px(content_w),
		height      = gui.px(pill_h),
		direction   = .Row,
		align_items = .Center,
		column_gap  = gui.px(2),
	}, {})

	hidden_count := 0
	// Track drag-to-reorder for tabs in Pill 2.
	tab_dragging := scroll != nil && scroll.drag_kind == .Tab && scroll.drag_id != 0
	if tab_dragging {
		if !gui.mouse_down(ui) {
			if scroll.drag_active {
				vp_left := rect.x + TB_STRIP_PAD
				local_x := pointer_pos.x - vp_left + scroll_x
				best_beside: u32 = 0
				best_after := false
				for k in 0 ..< n {
					it := &items[k]
					if it.tab_id == scroll.drag_id do continue
					mid := it.x + it.w * 0.5
					if local_x < mid {
						best_beside = it.tab_id
						best_after = false
						break
					}
					best_beside = it.tab_id
					best_after = true
				}
				if best_beside != 0 {
					res.move_tab_id = scroll.drag_id
					res.move_tab_beside_id = best_beside
					res.move_tab_after = best_after
				}
			}
			scroll.drag_kind = .None
			scroll.drag_id = 0
			scroll.drag_active = false
			tab_dragging = false
		} else if abs(pointer_pos.x - scroll.drag_press_x) >= 6 {
			scroll.drag_active = true
		}
	}

	if scroll != nil && active_pos >= 0 {
		act := &items[active_pos]
		dragged := tab_dragging && scroll.drag_active && scroll.drag_id == act.tab_id
		slide := &scroll.tab_slide
		active_slide_step(slide, ui, tabs.entries[act.tab_idx].group_id, act.tab_id, act.x, act.w, term_color(p.surface_raised))
		active_slide_node(slide, ui, pill_h, TB_TAB_H, {
			bg            = slide.color,
			top_highlight = term_color(p.top_highlight),
			border_color  = term_color(p.border_strong),
			border_width  = 1,
			shadow        = term_shadow(p.shadow_xs),
			opacity       = content_op * (0.45 if dragged else 1),
		})
	}

	for k in 0 ..< n {
		it := &items[k]
		clipped := overflow && (it.x < scroll_x - 2 || it.x + it.w > scroll_x + vp_w + 2)
		if clipped {
			hidden_count += 1
		}
		vis_span := min(it.x + it.w, scroll_x + vp_w) - max(it.x, scroll_x)
		if !overflow || vis_span >= min(it.w - 4, vp_w * 0.6) {
			if res.visible_tab_count < len(res.visible_tab_ids) {
				res.visible_tab_ids[res.visible_tab_count] = it.tab_id
				res.visible_tab_count += 1
			}
		}

		tab_w := it.w
		is_dragged := tab_dragging && scroll.drag_active && scroll.drag_id == it.tab_id
		tab_n := gui.node_open(ui, "tb_tab", {
			width       = gui.px(tab_w),
			height      = gui.px(TB_TAB_H),
			shrink      = 0,
			padding     = {left = gui.px(TB_TAB_PAD_X), right = gui.px(TB_TAB_PAD_X)},
			align_items = .Center,
			column_gap  = gui.px(TB_TAB_GAP),
		}, {}, key = u64(it.tab_id))
		tr := gui.response(ui, tab_n)
		// Hover by rect as well as tr, because the nested × close button takes ui.hot
		// from tab_n as soon as the pointer moves onto it (which would otherwise clear
		// show_close and unmount × before it can be clicked).
		in_tab_rect := false
		if !gui.modal_active(ui) {
			mpos := gui.mouse_pos(ui)
			if trect, tok := gui.node_rect(ui, tab_n); tok && _tb_rect_contains(trect, mpos) {
				if vrect, vok := gui.node_rect(ui, vp_n); vok && _tb_rect_contains(vrect, mpos) {
					in_tab_rect = true
				}
			}
		}
		hovered := .Hovered in tr || in_tab_rect
		tvis := gui.Visual {
			radius  = TB_TAB_H * 0.5,
			cursor  = .Pointer,
			flags   = {.Hit, .Clip},
			opacity = content_op * (0.45 if is_dragged else 1.0),
		}
		if hovered && !it.active do tvis.bg = term_color(p.pill_hover)
		gui.node_set_visual(ui, tab_n, tvis)

		show_close := hovered && len(tabs.entries) > 1 && !tab_dragging
		show_status := !show_close || tab_w >= TB_TAB_STATUS_AND_CLOSE_W
		st_w := _tb_tab_status_width(ui, it.status, it.has_pct, it.progress) if show_status else f32(0)
		close_w := (TB_TAB_CLOSE_SIZE + TB_TAB_GAP) if show_close else f32(0)
		// Reserve exact space for the inline hover × button and status indicator so × never overlaps the title.
		title_max_w := max(f32(18), tab_w - 2 * TB_TAB_PAD_X - TB_TAB_ICON - TB_TAB_GAP - close_w - st_w)
		title_trunc_buf: [128]u8
		title_disp := _tb_truncate_text(ui, it.title, TB_TAB_FONT, title_max_w, title_trunc_buf[:])
		title_fg := term_color(p.text if (it.active || hovered) else p.text_muted)
		_tb_draw_tab_icon(ui, icons, it.session, it.active || hovered)
		if hovered && !tab_dragging do _tb_record_tab_hint(ui, hint, tab_n, it.title, session_ref_of(clients, it.session).id)
		// The status follows the title; the room left over stays between them and the ×, so a
		// status never looks like the next tab's.
		gui.node_open(ui, "tb_tab_body", {
			grow        = 1,
			shrink      = 1,
			min_width   = gui.px(0),
			direction   = .Row,
			align_items = .Center,
			column_gap  = gui.px(TB_TAB_GAP),
		}, {})
		gui.node_open(ui, "tb_tab_title", {shrink = 1, min_width = gui.px(0)}, {
			text_color  = title_fg,
			font_size   = TB_TAB_FONT,
			font_weight = .Semi_Bold if it.active else .Medium,
			flags       = {.Clip},
		}, title_disp)
		gui.node_close(ui)

		if show_status {
			#partial switch it.status {
			case .Failed:
				gui.node_open(ui, "tb_st_d", {width = gui.px(TB_GROUP_DOT), height = gui.px(TB_GROUP_DOT), shrink = 0}, {bg = term_color(p.danger), radius = TB_GROUP_DOT * 0.5})
				gui.node_close(ui)
				gui.node_open(ui, "tb_st_t", {shrink = 0}, {text_color = term_color(p.danger), font_size = TB_TAB_STATUS_FONT, font_weight = .Semi_Bold}, "failed")
				gui.node_close(ui)
			case .Needs_You:
				gui.node_open(ui, "tb_st_d", {width = gui.px(TB_GROUP_DOT), height = gui.px(TB_GROUP_DOT), shrink = 0}, {bg = term_color(p.warning), radius = TB_GROUP_DOT * 0.5})
				gui.node_close(ui)
				gui.node_open(ui, "tb_st_t", {shrink = 0}, {text_color = term_color(p.warning), font_size = TB_TAB_STATUS_FONT, font_weight = .Semi_Bold}, "needs you")
				gui.node_close(ui)
			case .Unread:
				gui.node_open(ui, "tb_st_d", {width = gui.px(TB_GROUP_DOT), height = gui.px(TB_GROUP_DOT), shrink = 0}, {bg = term_color(p.accent), radius = TB_GROUP_DOT * 0.5})
				gui.node_close(ui)
			case .Running:
				gui_widgets.spinner(ui, TB_RING_SIZE, TB_RING_W, term_color(p.accent))
				if it.has_pct {
					pbuf: [8]u8
					ps := fmt.bprintf(pbuf[:], "%d%%", it.progress)
					gui.node_open(ui, "tb_st_p", {shrink = 0}, {text_color = term_color(p.accent), font_size = TB_TAB_STATUS_FONT, font_weight = .Semi_Bold}, ps)
					gui.node_close(ui)
				}
			}
		}

		gui.node_close(ui) // tb_tab_body

		close_clicked := false
		if show_close {
			cn := gui.node_open(ui, "tb_tab_close", {
				width       = gui.px(TB_TAB_CLOSE_SIZE),
				height      = gui.px(TB_TAB_CLOSE_SIZE),
				shrink      = 0,
				margin      = {right = gui.px(-4)},
				justify     = .Center,
				align_items = .Center,
			}, {}, key = u64(it.tab_id) | (u64(1) << 32))
			cr := gui.response(ui, cn)
			chov := .Hovered in cr
			gui.node_set_visual(ui, cn, {
				bg     = term_color(p.danger_soft) if chov else 0,
				radius = TB_TAB_CLOSE_SIZE * 0.5,
				cursor = .Pointer,
				flags  = {.Hit},
			})
			gui.node_open(ui, "tb_tab_x", {shrink = 0}, {
				text_color  = term_color(p.danger if chov else p.text_muted),
				font_size   = TB_TAB_CLOSE_FONT,
				font_weight = .Semi_Bold,
			}, "×")
			gui.node_close(ui)
			gui.node_close(ui)
			close_clicked = .Clicked in cr
		}

		gui.node_close(ui)

		if scroll != nil && .Pressed in tr && gui.mouse_pressed(ui) && !close_clicked && n > 1 {
			scroll.drag_kind = .Tab
			scroll.drag_id = it.tab_id
			scroll.drag_press_x = pointer_pos.x
			scroll.drag_active = false
		}
		if close_clicked {
			res.close_tab_id = it.tab_id
		} else if .Clicked in tr && !is_dragged && (!it.active || overview_shown) {
			res.select_tab_id = it.tab_id
		}
		if .Right_Clicked in tr {
			res.tab_menu_tab_id = it.tab_id
			res.tab_menu_pos = pointer_pos
		}
	}
	if tab_dragging && scroll.drag_active {
		vp_left := rect.x + TB_STRIP_PAD
		ind_x := clamp(pointer_pos.x - vp_left + scroll_x, f32(0), max(f32(0), content_w - 2))
		gui.node_open(ui, "tb_tab_drop_ind", {
			position = .Absolute,
			inset    = {left = gui.px(ind_x), top = gui.px((pill_h - TB_TAB_H) * 0.5)},
			width    = gui.px(2),
			height   = gui.px(TB_TAB_H),
		}, {bg = term_color(p.accent), radius = 1})
		gui.node_close(ui)
	}
	gui.node_close(ui) // tb_tab_track
	gui.node_close(ui) // tb_tab_vp

	if overflow {
		if _tb_build_overflow_badge(ui, max(1, hidden_count), content_op, 0x5442_544F, hint, "Show all tabs") {
			res.tab_overflow_clicked = true
		}
	}

	// Trailing "+" New Tab button — always pinned on the right edge of Pill 2.
	add_n := gui.node_open(ui, "tb_new_tab", {
		width       = gui.px(TB_NEW_TAB_SIZE),
		height      = gui.px(TB_NEW_TAB_SIZE),
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
	}, {}, key = 0x5442_4E54)
	add_r := gui.response(ui, add_n)
	add_hov := .Hovered in add_r
	gui.node_set_visual(ui, add_n, {
		bg      = term_color(p.pill_hover) if add_hov else 0,
		radius  = TB_NEW_TAB_SIZE * 0.5,
		cursor  = .Pointer,
		flags   = {.Hit},
		opacity = content_op,
	})
	gui.node_open(ui, "tb_new_tab_txt", {shrink = 0}, {
		text_color  = term_color(p.text if add_hov else p.text_muted),
		font_size   = TB_NEW_TAB_FONT,
		font_weight = .Medium,
	}, "+")
	gui.node_close(ui)
	gui.node_close(ui)
	if add_hov do _tb_record_hint(ui, hint, add_n, "New Tab")
	if .Clicked in add_r do res.new_tab_clicked = true

	return rect
}

// top_bar_build_navigation ALWAYS builds Pill 1 (Group Switcher: traffic lights + General +
// groups + New Group) and Pill 2 (Active-Group Tab Strip: tabs + New Tab) separately so tabs
// always live in Pill 2 regardless of group count, plus the Ghost Flat Global Zone.
top_bar_build_navigation :: proc(
	ui: ^gui.Ui,
	props: Gui_Pill_Props,
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	clients: ^client_feat.Client_Set,
	icons: ^Program_Icon_Store,
	reg: ^sess_feat.Session_Registry,
	scroll: ^Top_Bar_Scroll_State,
	max_left_right_x: f32,
	pointer_pos: [2]f32,
	bg_popover_open, overview_shown: bool,
	res: ^Top_Bar_Result,
) {
	if ui == nil || tabs == nil do return
	_, active := tabs_feat.tabs_manager_get_active(tabs)
	if active == nil do return

	margin := max(f32(8.0), props.window_margin)
	pill_h := min(PILL_H, props.bar_h)
	pill_y := (props.bar_h - pill_h) * 0.5 + props.offset_y

	// Ghost Flat Global Zone (far-right, always fixed)
	hint: _TB_Hover_Hint
	global_opacity := props.alpha * (UNFOCUSED_OPACITY if props.dimmed else f32(1))
	top_bar_build_global_zone(ui, reg, props.screen_w, margin, pill_y, pill_h, global_opacity, bg_popover_open, overview_shown, res, &hint)

	ungrouped_count := 0
	for &t in tabs.entries do if t.group_id == 0 do ungrouped_count += 1

	// Pill 1: ALWAYS Group Switcher (fused with macOS traffic lights). It has its share of the
	// width, and beyond it what the tabs leave free, up to TB_GROUP_PILL_MAX of the window.
	tab_items: _Tab_Items = ---
	_tb_collect_tabs(ui, tabs, mux, clients, active.group_id, &tab_items)
	left_w := max_left_right_x - margin
	tabs_leave := left_w - TOP_BAR_GAP - TB_STRIP_CHROME_W - tab_items.natural_w
	group_max_w := max(f32(170), left_w * TB_GROUP_PILL_SHARE, min(tabs_leave, props.screen_w * TB_GROUP_PILL_MAX))
	grp_rect := _tb_build_group_pill(ui, props, tabs, mux, scroll, active.group_id, ungrouped_count, margin, pill_y, pill_h, group_max_w, pointer_pos, res, &hint)
	res.left_pill_rect = grp_rect

	// Pill 2: ALWAYS Active-Group Tab Strip (8px right of Pill 1).
	strip_x := grp_rect.x + grp_rect.w + TOP_BAR_GAP
	strip_budget := max(TB_TAB_MIN_W + 44, max_left_right_x - strip_x)
	strip_rect := _tb_build_tab_strip(ui, props, tabs, &tab_items, clients, icons, scroll, strip_x, pill_y, pill_h, strip_budget, pointer_pos, overview_shown, res, &hint)
	res.tab_strip_rect = strip_rect
	res.left_end_x = strip_rect.x + strip_rect.w

	_tb_draw_hover_hint(ui, &hint, props.screen_w, global_opacity)
}

// top_bar_popover_build draws the active floating popover (Popup Picker or Background Sessions)
// and a transparent dismiss backdrop below the top bar. Zero allocations.
top_bar_popover_build :: proc(
	ui: ^gui.Ui,
	kind: Top_Bar_Popover_Kind,
	window_size: [2]f32,
	bar_h, pill_y, pill_h: f32,
	popup_right_x: f32,
	chips: ^Popup_Chips_View,
	reg: ^sess_feat.Session_Registry,
	bg_sel: ^Top_Bar_Bg_Select_State,
	home: string,
	res: ^Top_Bar_Result,
) {
	if ui == nil || kind == .None do return

	// Transparent click-outside backdrop below the top bar so top-bar controls stay 1-click live.
	bd_y := max(bar_h, pill_y + pill_h)
	bd := gui.node_open(ui, "tb_popover_backdrop", {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(bd_y)},
		width    = gui.px(window_size.x),
		height   = gui.px(max(0, window_size.y - bd_y)),
	}, {flags = {.Hit}}, key = 0x5442_5042)
	bd_r := gui.response(ui, bd)
	gui.node_close(ui)
	if .Pressed in bd_r || .Clicked in bd_r {
		res.popover_dismissed = true
	}

	pop_y := pill_y + pill_h + TB_POPOVER_TOP_GAP
	switch kind {
	case .None:
		return

	case .Popups:
		if chips == nil || chips.count == 0 {
			res.popover_dismissed = true
			return
		}
		pop_w := min(TB_POPOVER_POPUPS_W, max(f32(180), window_size.x - 16))
		pop_x := clamp(popup_right_x - pop_w, f32(8), max(f32(8), window_size.x - pop_w - 8))
		_tb_build_popups_popover(ui, pop_x, pop_y, pop_w, chips, res)

	case .Background:
		if reg == nil || len(reg.entries) == 0 {
			res.popover_dismissed = true
			return
		}
		pop_w := min(TB_POPOVER_BG_W, max(f32(220), window_size.x - 16))
		pop_x := max(f32(8), window_size.x - pop_w - 8)
		_tb_build_bg_popover(ui, pop_x, pop_y, pop_w, reg, bg_sel, home, res)
	}
}

@(private = "file")
_tb_build_popups_popover :: proc(
	ui: ^gui.Ui,
	x, y, w: f32,
	chips: ^Popup_Chips_View,
	res: ^Top_Bar_Result,
) {
	p := term_palette()
	panel := gui.node_open(ui, "tb_popups_popover", {
		position   = .Absolute,
		inset      = {left = gui.px(x), top = gui.px(y)},
		width      = gui.px(w),
		max_height = gui.px(TB_POPOVER_MAX_H),
		direction  = .Column,
		padding    = {left = gui.px(TB_POPOVER_PAD), right = gui.px(TB_POPOVER_PAD), top = gui.px(TB_POPOVER_PAD), bottom = gui.px(TB_POPOVER_PAD)},
		row_gap    = gui.px(2),
	}, {
		bg            = term_color(p.panel_bg),
		border_color  = term_color(p.border_strong),
		border_width  = 1,
		top_highlight = term_color(p.top_highlight),
		bottom_shade  = term_color(p.bottom_shade),
		radius        = TB_POPOVER_RADIUS,
		shadow        = term_shadow(p.shadow_menu),
		flags         = {.Hit, .Clip, .Reads_Size},
	}, key = 0x5442_5050)
	defer gui.node_close(ui)
	res.popover_rect, _ = gui.node_rect(ui, panel)

	// Header row
	gui.node_open(ui, "tb_pp_head", {
		direction   = .Row,
		align_items = .Center,
		padding     = {left = gui.px(8), right = gui.px(4), top = gui.px(4), bottom = gui.px(6)},
		column_gap  = gui.px(6),
	}, {})
	hbuf: [32]u8
	htxt := fmt.bprintf(hbuf[:], "Popups (%d)", chips.count)
	gui.node_open(ui, "tb_pp_title", {grow = 1}, {text_color = term_color(p.text_muted), font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, htxt)
	gui.node_close(ui)

	ov_n := gui.node_open(ui, "tb_pp_ov", {height = gui.px(TB_POPOVER_HEAD_BTN_H), padding = {left = gui.px(6), right = gui.px(6)}, align_items = .Center}, {})
	ov_r := gui.response(ui, ov_n)
	gui.node_set_visual(ui, ov_n, {
		bg     = term_color(p.row_hover) if .Hovered in ov_r else 0,
		radius = 5,
		cursor = .Pointer,
		flags  = {.Hit},
	})
	gui.node_open(ui, "tb_pp_ov_t", {shrink = 0}, {text_color = term_color(p.text if .Hovered in ov_r else p.text_muted), font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, "Overview")
	gui.node_close(ui)
	gui.node_close(ui)
	if .Clicked in ov_r do res.popups_open_overview = true

	new_n := gui.node_open(ui, "tb_pp_new", {height = gui.px(TB_POPOVER_HEAD_BTN_H), padding = {left = gui.px(7), right = gui.px(7)}, align_items = .Center}, {})
	new_r := gui.response(ui, new_n)
	gui.node_set_visual(ui, new_n, {
		bg     = term_color(p.surface_hover if .Hovered in new_r else p.surface_raised),
		radius = 5,
		cursor = .Pointer,
		flags  = {.Hit},
	})
	gui.node_open(ui, "tb_pp_new_t", {shrink = 0}, {text_color = term_color(p.text), font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, "+ New")
	gui.node_close(ui)
	gui.node_close(ui)
	if .Clicked in new_r do res.popup_new_clicked = true
	gui.node_close(ui)

	gui.node_open(ui, "tb_pp_div", {height = gui.px(1), margin = {bottom = gui.px(2)}}, {bg = term_color(p.divider)})
	gui.node_close(ui)

	// The list scrolls under the pinned header; its state goes with the popover, so it opens at the top.
	content_h := f32(chips.count) * (TB_PP_ROW_H + TB_PP_ROW_GAP) - TB_PP_ROW_GAP
	_, _ = gui_widgets.scroll_area(ui, {height = gui.px(min(content_h, TB_PP_LIST_MAX_H)), shrink = 0}, gap = TB_PP_ROW_GAP)
	for i in 0 ..< chips.count {
		chip := &chips.chips[i]
		rn := gui.node_open(ui, "tb_pp_row", {
			height      = gui.px(TB_PP_ROW_H),
			shrink      = 0,
			padding     = {left = gui.px(TB_POPOVER_ROW_PAD), right = gui.px(TB_PP_ROW_PAD_RIGHT)},
			direction   = .Row,
			align_items = .Center,
			column_gap  = gui.px(8),
		}, {}, key = chip.id)
		rr := gui.response(ui, rn)
		gui.node_set_visual(ui, rn, {
			bg     = term_color(p.surface_raised) if chip.open else (term_color(p.row_hover) if .Hovered in rr else 0),
			radius = 7,
			cursor = .Pointer,
			flags  = {.Hit},
		})
		if chip.icon.key != 0 {
			gui.node_open(ui, "tb_pp_ic", {width = gui.px(20), height = gui.px(20), shrink = 0}, {image = chip.icon, radius = gui_widgets.icon_radius(20)})
			gui.node_close(ui)
		} else {
			gui.node_open(ui, "tb_pp_av", {width = gui.px(20), height = gui.px(20), shrink = 0, justify = .Center, align_items = .Center}, {bg = chip.avatar_color, radius = 10})
			if len(chip.letter) > 0 {
				gui.node_open(ui, "tb_pp_lt", {shrink = 0}, {text_color = term_color(p.text_on_accent), font_size = TOP_BAR_META_FONT, font_weight = .Bold}, chip.letter)
				gui.node_close(ui)
			}
			gui.node_close(ui)
		}
		gui.node_open(ui, "tb_pp_lbl", {grow = 1, min_width = gui.px(0)}, {
			text_color  = term_color(p.text),
			font_size   = TOP_BAR_NAME_FONT,
			font_weight = .Semi_Bold,
			flags       = {.Clip},
		}, chip.label)
		gui.node_close(ui)
		if len(chip.status) > 0 {
			gui.node_open(ui, "tb_pp_st", {shrink = 0}, {text_color = chip.status_color, font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, chip.status)
			gui.node_close(ui)
		} else if chip.running {
			gui_widgets.spinner(ui, TB_RING_SIZE, TB_RING_W, term_color(p.accent))
		}
		cn := gui.node_open(ui, "tb_pp_cls", {width = gui.px(20), height = gui.px(20), shrink = 0, justify = .Center, align_items = .Center}, {}, key = chip.id ~ 0x5050_434C)
		cr := gui.response(ui, cn)
		chov := .Hovered in cr
		gui.node_set_visual(ui, cn, {
			bg     = term_color(p.danger_soft if chov else 0),
			radius = 5,
			cursor = .Pointer,
			flags  = {.Hit},
		})
		gui.node_open(ui, "tb_pp_cls_t", {shrink = 0}, {text_color = term_color(p.danger if chov else p.text_faint), font_size = TB_TAB_CLOSE_FONT, font_weight = .Semi_Bold}, "×")
		gui.node_close(ui)
		gui.node_close(ui)
		gui.node_close(ui)
		if .Clicked in cr {
			res.popup_close = chips.targets[i]
		} else if .Clicked in rr {
			res.popup_toggle = chips.targets[i]
		}
	}
}

@(private = "file")
_tb_elapsed_into :: proc(buf: []u8, seconds: u32) -> string {
	MINUTE :: 60
	HOUR :: 60 * MINUTE
	DAY :: 24 * HOUR
	switch {
	case seconds < MINUTE: return fmt.bprintf(buf, "%ds", seconds)
	case seconds < HOUR:   return fmt.bprintf(buf, "%dm", seconds / MINUTE)
	case seconds < DAY:    return fmt.bprintf(buf, "%dh", seconds / HOUR)
	}
	return fmt.bprintf(buf, "%dd", seconds / DAY)
}

@(private = "file")
TB_BG_ROW_H :: f32(44)
@(private = "file")
TB_BG_LIST_MAX_H :: f32(246)
@(private = "file")
TB_BG_CHECK_SIZE :: f32(14)
@(private = "file")
TB_BG_GAP :: f32(6) // between the parts of a row
@(private = "file")
TB_BG_BTN_H :: f32(24)
@(private = "file")
TB_BG_BTN_PAD_X :: f32(7)
@(private = "file")
TB_BG_REMOTE_PAD :: f32(4)

// _tb_bg_text_btn_w is the width of a row's Peek or Tab button.
@(private = "file")
_tb_bg_text_btn_w :: proc(ui: ^gui.Ui, label: string) -> f32 {
	return _tb_measure_w(ui, label, TOP_BAR_META_FONT) + 2 * TB_BG_BTN_PAD_X
}

@(private = "file")
_tb_bg_sel_has :: proc "contextless" (s: ^Top_Bar_Bg_Select_State, id: u32) -> bool {
	if s == nil || id == 0 do return false
	for i in 0 ..< s.count do if s.ids[i] == id do return true
	return false
}

@(private = "file")
_tb_bg_sel_toggle :: proc "contextless" (s: ^Top_Bar_Bg_Select_State, id: u32) {
	if s == nil || id == 0 do return
	for i in 0 ..< s.count {
		if s.ids[i] == id {
			for j := i; j + 1 < s.count; j += 1 do s.ids[j] = s.ids[j + 1]
			s.count -= 1
			return
		}
	}
	if s.count < len(s.ids) {
		s.ids[s.count] = id
		s.count += 1
	}
}

@(private = "file")
_tb_bg_sel_prune :: proc(s: ^Top_Bar_Bg_Select_State, reg: ^sess_feat.Session_Registry) {
	if s == nil || reg == nil do return
	w := 0
	for i in 0 ..< s.count {
		id := s.ids[i]
		if sess_feat.session_registry_find(reg, id, "") != nil {
			s.ids[w] = id
			w += 1
		}
	}
	s.count = w
}

@(private = "file")
_tb_bg_sel_select_all :: proc(s: ^Top_Bar_Bg_Select_State, reg: ^sess_feat.Session_Registry) {
	if s == nil || reg == nil do return
	s.count = 0
	for &e in reg.entries {
		if e.peer.len != 0 || e.id == 0 do continue
		if s.count >= len(s.ids) do break
		s.ids[s.count] = e.id
		s.count += 1
	}
}

@(private = "file")
_tb_build_bg_popover :: proc(
	ui: ^gui.Ui,
	x, y, w: f32,
	reg: ^sess_feat.Session_Registry,
	bg_sel: ^Top_Bar_Bg_Select_State,
	home: string,
	res: ^Top_Bar_Result,
) {
	p := term_palette()
	local_count := 0
	for &e in reg.entries do if e.peer.len == 0 do local_count += 1
	if bg_sel != nil {
		_tb_bg_sel_prune(bg_sel, reg)
		if local_count == 0 do top_bar_bg_select_reset(bg_sel)
	}
	selecting := bg_sel != nil && bg_sel.active

	panel := gui.node_open(ui, "tb_bg_popover", {
		position   = .Absolute,
		inset      = {left = gui.px(x), top = gui.px(y)},
		width      = gui.px(w),
		max_height = gui.px(TB_POPOVER_MAX_H),
		direction  = .Column,
		padding    = {left = gui.px(TB_POPOVER_PAD), right = gui.px(TB_POPOVER_PAD), top = gui.px(TB_POPOVER_PAD), bottom = gui.px(TB_POPOVER_PAD)},
		row_gap    = gui.px(2),
	}, {
		bg            = term_color(p.panel_bg),
		border_color  = term_color(p.border_strong),
		border_width  = 1,
		top_highlight = term_color(p.top_highlight),
		bottom_shade  = term_color(p.bottom_shade),
		radius        = TB_POPOVER_RADIUS,
		shadow        = term_shadow(p.shadow_menu),
		flags         = {.Hit, .Clip, .Reads_Size},
	}, key = 0x5442_4250)
	defer gui.node_close(ui)
	res.popover_rect, _ = gui.node_rect(ui, panel)

	// Header row
	gui.node_open(ui, "tb_bg_head", {
		direction   = .Row,
		align_items = .Center,
		padding     = {left = gui.px(8), right = gui.px(4), top = gui.px(4), bottom = gui.px(6)},
		column_gap  = gui.px(4),
	}, {})
	hbuf: [48]u8
	htxt: string
	if selecting {
		htxt = fmt.bprintf(hbuf[:], "%d selected", bg_sel.count) if bg_sel.count > 0 else "Select to kill"
	} else {
		htxt = fmt.bprintf(hbuf[:], "Background Sessions (%d)", len(reg.entries))
	}
	gui.node_open(ui, "tb_bg_title", {grow = 1}, {text_color = term_color(p.text if selecting && bg_sel.count > 0 else p.text_muted), font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, htxt)
	gui.node_close(ui)

	if selecting {
		all_selected := bg_sel.count >= local_count && local_count > 0
		all_n := gui.node_open(ui, "tb_bg_sel_all", {height = gui.px(TB_POPOVER_HEAD_BTN_H), padding = {left = gui.px(6), right = gui.px(6)}, align_items = .Center}, {}, key = 0x5442_4241)
		all_r := gui.response(ui, all_n)
		gui.node_set_visual(ui, all_n, {
			bg     = term_color(p.row_hover) if .Hovered in all_r else 0,
			radius = 5,
			cursor = .Pointer,
			flags  = {.Hit},
		})
		gui.node_open(ui, "tb_bg_sel_all_t", {shrink = 0}, {text_color = term_color(p.text if .Hovered in all_r else p.text_muted), font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, "None" if all_selected else "All")
		gui.node_close(ui)
		gui.node_close(ui)
		if .Clicked in all_r {
			if all_selected do bg_sel.count = 0
			else do _tb_bg_sel_select_all(bg_sel, reg)
		}

		cn := gui.node_open(ui, "tb_bg_sel_cancel", {height = gui.px(TB_POPOVER_HEAD_BTN_H), padding = {left = gui.px(6), right = gui.px(6)}, align_items = .Center}, {}, key = 0x5442_4243)
		cr := gui.response(ui, cn)
		gui.node_set_visual(ui, cn, {
			bg     = term_color(p.row_hover) if .Hovered in cr else 0,
			radius = 5,
			cursor = .Pointer,
			flags  = {.Hit},
		})
		gui.node_open(ui, "tb_bg_sel_cancel_t", {shrink = 0}, {text_color = term_color(p.text if .Hovered in cr else p.text_muted), font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, "Cancel")
		gui.node_close(ui)
		gui.node_close(ui)
		if .Clicked in cr do top_bar_bg_select_reset(bg_sel)
	} else {
		if bg_sel != nil && local_count > 0 {
			sn := gui.node_open(ui, "tb_bg_sel_btn", {height = gui.px(TB_POPOVER_HEAD_BTN_H), padding = {left = gui.px(6), right = gui.px(6)}, align_items = .Center}, {}, key = 0x5442_4253)
			sr := gui.response(ui, sn)
			gui.node_set_visual(ui, sn, {
				bg     = term_color(p.row_hover) if .Hovered in sr else 0,
				radius = 5,
				cursor = .Pointer,
				flags  = {.Hit},
			})
			gui.node_open(ui, "tb_bg_sel_btn_t", {shrink = 0}, {text_color = term_color(p.text if .Hovered in sr else p.text_muted), font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, "Select")
			gui.node_close(ui)
			gui.node_close(ui)
			if .Clicked in sr {
				bg_sel.active = true
				bg_sel.count = 0
			}
		}

		ov_n := gui.node_open(ui, "tb_bg_ov", {height = gui.px(TB_POPOVER_HEAD_BTN_H), padding = {left = gui.px(6), right = gui.px(6)}, align_items = .Center}, {}, key = 0x5442_424F)
		ov_r := gui.response(ui, ov_n)
		gui.node_set_visual(ui, ov_n, {
			bg     = term_color(p.row_hover) if .Hovered in ov_r else 0,
			radius = 5,
			cursor = .Pointer,
			flags  = {.Hit},
		})
		gui.node_open(ui, "tb_bg_ov_t", {shrink = 0}, {text_color = term_color(p.text if .Hovered in ov_r else p.text_muted), font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, "Overview")
		gui.node_close(ui)
		gui.node_close(ui)
		if .Clicked in ov_r do res.bg_open_overview = true
	}
	gui.node_close(ui)

	gui.node_open(ui, "tb_bg_div", {height = gui.px(1), margin = {bottom = gui.px(2)}}, {bg = term_color(p.divider)})
	gui.node_close(ui)

	// Scrollable list viewport so header and select-mode footer stay pinned on long lists.
	n_rows := len(reg.entries)
	row_gap :: f32(2)
	content_h := f32(n_rows) * TB_BG_ROW_H + f32(max(0, n_rows - 1)) * row_gap
	vp_h := min(content_h, TB_BG_LIST_MAX_H)
	max_scroll_y := max(f32(0), content_h - vp_h)
	scroll_y: f32 = 0
	if bg_sel != nil {
		bg_sel.scroll_y = clamp(bg_sel.scroll_y, 0, max_scroll_y)
		scroll_y = bg_sel.scroll_y
	}

	vp_n := gui.node_open(ui, "tb_bg_list_vp", {
		width    = gui.pct(100),
		height   = gui.px(vp_h),
		shrink   = 0,
		overflow = {.Hidden, .Hidden},
	}, {flags = {.Hit, .Clip}}, key = 0x5442_4256)
	if bg_sel != nil && max_scroll_y > 0.5 {
		dy := gui.scroll_delta(ui, vp_n).y
		if dy != 0 {
			bg_sel.scroll_y = clamp(bg_sel.scroll_y + dy, 0, max_scroll_y)
			scroll_y = bg_sel.scroll_y
		}
	}

	gui.node_open(ui, "tb_bg_list_track", {
		position  = .Absolute,
		inset     = {left = gui.px(0), top = gui.px(-scroll_y)},
		width     = gui.pct(100),
		height    = gui.px(content_h),
		direction = .Column,
		row_gap   = gui.px(row_gap),
	}, {})

	row_w := w - 2 * TB_POPOVER_PAD - 2 * TB_POPOVER_ROW_PAD
	text_btns_w := _tb_bg_text_btn_w(ui, "Peek") + _tb_bg_text_btn_w(ui, "Tab") + 2 * TB_BG_GAP
	remote_w := _tb_measure_w(ui, "remote", TOP_BAR_META_FONT) + 2 * TB_BG_REMOTE_PAD + TB_BG_GAP

	for &entry, idx in reg.entries {
		rkey := (u64(entry.id) << 16) | u64(idx + 1)
		is_local := entry.peer.len == 0
		checked := selecting && is_local && _tb_bg_sel_has(bg_sel, entry.id)
		// What the checkbox, the tag or the buttons beside it leave for the name and folder.
		info_w := row_w
		switch {
		case selecting && is_local: info_w -= TB_BG_CHECK_SIZE + TB_BG_GAP
		case selecting:             info_w -= remote_w
		case is_local:              info_w -= text_btns_w + TB_BG_BTN_H + TB_BG_GAP
		case:                       info_w -= text_btns_w
		}
		rn := gui.node_open(ui, "tb_bg_row", {
			height      = gui.px(TB_BG_ROW_H),
			shrink      = 0,
			padding     = {left = gui.px(TB_POPOVER_ROW_PAD), right = gui.px(TB_POPOVER_ROW_PAD)},
			direction   = .Row,
			align_items = .Center,
			column_gap  = gui.px(TB_BG_GAP),
		}, {}, key = rkey)
		rr := gui.response(ui, rn)
		rhov := .Hovered in rr
		row_clickable := !selecting || is_local
		gui.node_set_visual(ui, rn, {
			bg      = term_color(p.row_hover) if (row_clickable && (rhov || checked)) else 0,
			radius  = 7,
			cursor  = .Pointer if row_clickable else .Default,
			flags   = {.Hit} if row_clickable else {},
			opacity = 0.5 if (selecting && !is_local) else 1,
		})

		if selecting && is_local {
			cb_vis := gui.Visual {
				radius = 4,
			}
			if checked {
				cb_vis.bg = term_color(p.accent)
			} else {
				cb_vis.border_color = term_color(p.border_strong)
				cb_vis.border_width = 1.25
			}
			gui.node_open(ui, "tb_bg_chk", {
				width       = gui.px(TB_BG_CHECK_SIZE),
				height      = gui.px(TB_BG_CHECK_SIZE),
				shrink      = 0,
				justify     = .Center,
				align_items = .Center,
			}, cb_vis)
			if checked {
				gui.node_open(ui, "tb_bg_chk_t", {shrink = 0}, {
					text_color  = term_color(p.text_on_accent),
					font_size   = 9.5,
					font_weight = .Bold,
				}, "✓")
				gui.node_close(ui)
			}
			gui.node_close(ui)
		}

		// Left info column (clipped so long command names never overlap status or action buttons)
		gui.node_open(ui, "tb_bg_info", {grow = 1, shrink = 1, min_width = gui.px(0), direction = .Column, row_gap = gui.px(2)}, {flags = {.Clip}})
		gui.node_open(ui, "tb_bg_top", {width = gui.pct(100), min_width = gui.px(0), direction = .Row, align_items = .Center, column_gap = gui.px(TB_BG_GAP)}, {flags = {.Clip}})
		st := overview_detached_status(&entry)
		// The status keeps its room; a name too long for the rest gets an ellipsis.
		name_max_w := info_w
		if st == .Running {
			name_max_w -= TB_BG_GAP + TB_RING_SIZE
		} else if st != .None {
			name_max_w -= 2 * TB_BG_GAP + TB_GROUP_DOT + _tb_measure_w(ui, overview_status_text(st), TOP_BAR_META_FONT)
		}
		name_buf: [128]u8
		name_lbl := _tb_truncate_text(ui, overview_session_label(&entry), TOP_BAR_NAME_FONT, name_max_w, name_buf[:])
		gui.node_open(ui, "tb_bg_name", {shrink = 1, min_width = gui.px(0)}, {
			text_color  = term_color(p.text),
			font_size   = TOP_BAR_NAME_FONT,
			font_weight = .Semi_Bold,
			flags       = {.Clip},
		}, name_lbl)
		gui.node_close(ui)

		if st == .Running {
			gui_widgets.spinner(ui, TB_RING_SIZE, TB_RING_W, term_color(p.accent))
		} else if st != .None {
			scol := overview_status_color(st)
			gui.node_open(ui, "tb_bg_sd", {width = gui.px(TB_GROUP_DOT), height = gui.px(TB_GROUP_DOT), shrink = 0}, {bg = scol, radius = TB_GROUP_DOT * 0.5})
			gui.node_close(ui)
			gui.node_open(ui, "tb_bg_st", {shrink = 0}, {text_color = scol, font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, overview_status_text(st))
			gui.node_close(ui)
		}
		gui.node_close(ui)

		// Subtitle: folder · session age (clarify that elapsed time is session age, not command duration)
		folder := hl.folder_name(sess_feat.registry_text(&entry.cwd), home)
		ebuf: [16]u8
		el := _tb_elapsed_into(ebuf[:], entry.elapsed_s)
		sub_buf: [128]u8
		sub_txt: string
		peer := sess_feat.registry_text(&entry.peer)
		if len(peer) > 0 && len(folder) > 0 {
			sub_txt = fmt.bprintf(sub_buf[:], "%s · %s · age %s", peer, folder, el)
		} else if len(folder) > 0 {
			sub_txt = fmt.bprintf(sub_buf[:], "%s · age %s", folder, el)
		} else {
			sub_txt = fmt.bprintf(sub_buf[:], "age %s", el)
		}
		sub_trunc_buf: [128]u8
		sub_disp := _tb_truncate_text(ui, sub_txt, TOP_BAR_META_FONT, info_w, sub_trunc_buf[:])
		gui.node_open(ui, "tb_bg_sub", {shrink = 1, min_width = gui.px(0)}, {
			text_color = term_color(p.text_muted),
			font_size  = TOP_BAR_META_FONT,
			flags      = {.Clip},
		}, sub_disp)
		gui.node_close(ui)
		gui.node_close(ui)

		if selecting {
			if !is_local {
				gui.node_open(ui, "tb_bg_rem", {shrink = 0, padding = {left = gui.px(TB_BG_REMOTE_PAD), right = gui.px(TB_BG_REMOTE_PAD)}}, {
					text_color  = term_color(p.text_faint),
					font_size   = TOP_BAR_META_FONT,
					font_weight = .Medium,
				}, "remote")
				gui.node_close(ui)
			}
			gui.node_close(ui)
			if is_local && .Clicked in rr {
				_tb_bg_sel_toggle(bg_sel, entry.id)
			}
			continue
		}

		// Right action buttons: Peek, Tab, and Kill (local only)
		peek_clicked := false
		tab_clicked := false
		kill_clicked := false

		pn := gui.node_open(ui, "tb_bg_peek", {height = gui.px(TB_BG_BTN_H), shrink = 0, padding = {left = gui.px(TB_BG_BTN_PAD_X), right = gui.px(TB_BG_BTN_PAD_X)}, align_items = .Center}, {}, key = rkey | (u64(1) << 48))
		pr := gui.response(ui, pn)
		gui.node_set_visual(ui, pn, {
			bg     = term_color(p.surface_hover if .Hovered in pr else p.surface_raised),
			radius = 5,
			cursor = .Pointer,
			flags  = {.Hit},
		})
		gui.node_open(ui, "tb_bg_pk_t", {shrink = 0}, {text_color = term_color(p.text), font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, "Peek")
		gui.node_close(ui)
		gui.node_close(ui)
		peek_clicked = .Clicked in pr

		tn := gui.node_open(ui, "tb_bg_tab", {height = gui.px(TB_BG_BTN_H), shrink = 0, padding = {left = gui.px(TB_BG_BTN_PAD_X), right = gui.px(TB_BG_BTN_PAD_X)}, align_items = .Center}, {}, key = rkey | (u64(2) << 48))
		tr := gui.response(ui, tn)
		gui.node_set_visual(ui, tn, {
			bg     = term_color(p.surface_hover if .Hovered in tr else p.surface_raised),
			radius = 5,
			cursor = .Pointer,
			flags  = {.Hit},
		})
		gui.node_open(ui, "tb_bg_tb_t", {shrink = 0}, {text_color = term_color(p.text), font_size = TOP_BAR_META_FONT, font_weight = .Semi_Bold}, "Tab")
		gui.node_close(ui)
		gui.node_close(ui)
		tab_clicked = .Clicked in tr

		if is_local {
			kn := gui.node_open(ui, "tb_bg_kill", {width = gui.px(TB_BG_BTN_H), height = gui.px(TB_BG_BTN_H), shrink = 0, justify = .Center, align_items = .Center}, {}, key = rkey | (u64(3) << 48))
			kr := gui.response(ui, kn)
			khov := .Hovered in kr
			gui.node_set_visual(ui, kn, {
				bg     = term_color(p.danger_soft if khov else p.surface_raised),
				radius = 5,
				cursor = .Pointer,
				flags  = {.Hit},
			})
			gui.node_open(ui, "tb_bg_kl_t", {shrink = 0}, {text_color = term_color(p.danger if khov else p.text_muted), font_size = TB_TAB_CLOSE_FONT, font_weight = .Semi_Bold}, "×")
			gui.node_close(ui)
			gui.node_close(ui)
			kill_clicked = .Clicked in kr
		}

		gui.node_close(ui)

		if kill_clicked {
			res.bg_kill_ids[0] = entry.id
			res.bg_kill_count = 1
		} else if tab_clicked {
			res.bg_attach_id = entry.id
			res.bg_attach_peer = entry.peer
		} else if peek_clicked || .Clicked in rr {
			res.bg_peek_id = entry.id
			res.bg_peek_peer = entry.peer
		}
	}
	gui.node_close(ui) // tb_bg_list_track
	gui.node_close(ui) // tb_bg_list_vp

	// Pinned footer in Select mode: Kill N Selected
	if selecting {
		gui.node_open(ui, "tb_bg_fdiv", {height = gui.px(1), margin = {top = gui.px(2), bottom = gui.px(2)}}, {bg = term_color(p.divider)})
		gui.node_close(ui)

		can_kill := bg_sel.count > 0
		kbuf: [32]u8
		klbl := fmt.bprintf(kbuf[:], "Kill %d Selected", bg_sel.count) if can_kill else "Kill Selected"
		kbn := gui.node_open(ui, "tb_bg_kill_sel", {
			height      = gui.px(28),
			shrink      = 0,
			justify     = .Center,
			align_items = .Center,
		}, {}, key = 0x5442_424B)
		kbr := gui.response(ui, kbn)
		kbg := term_color(p.surface_raised)
		if can_kill {
			kbg = _tb_tint_white(term_color(p.danger), 0.12) if .Hovered in kbr else term_color(p.danger)
		}
		gui.node_set_visual(ui, kbn, {
			bg     = kbg,
			radius = 7,
			cursor = .Pointer if can_kill else .Default,
			flags  = {.Hit} if can_kill else {},
		})
		gui.node_open(ui, "tb_bg_kill_sel_t", {shrink = 0}, {
			text_color  = term_color(p.text_on_accent if can_kill else p.text_faint),
			font_size   = TOP_BAR_NAME_FONT,
			font_weight = .Semi_Bold,
		}, klbl)
		gui.node_close(ui)
		gui.node_close(ui)
		if can_kill && .Clicked in kbr {
			n := min(bg_sel.count, len(res.bg_kill_ids))
			for i in 0 ..< n do res.bg_kill_ids[i] = bg_sel.ids[i]
			res.bg_kill_count = n
			top_bar_bg_select_reset(bg_sel)
		}
	}
}

// top_bar_sync_sig hashes all group, tab, and background-session inputs shown by the top bar
// so state changes invalidate the GUI immediately with zero steady-state allocations.
top_bar_sync_sig :: proc(
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	clients: ^client_feat.Client_Set,
	icons: ^Program_Icon_Store,
	reg: ^sess_feat.Session_Registry,
	popover: Top_Bar_Popover_Kind,
	bg_sel: ^Top_Bar_Bg_Select_State = nil,
) -> u64 {
	mix :: proc(p, v: u64) -> u64 { return (p ~ v) * 0x100000001B3 }
	h: u64 = 0xCBF29CE484222325
	h = mix(h, u64(popover))
	if bg_sel != nil {
		h = mix(h, u64(1 if bg_sel.active else 0) | (u64(bg_sel.count) << 8))
	}
	if tabs != nil {
		h = mix(h, u64(tabs.active_idx))
		h = mix(h, u64(len(tabs.groups)))
		for &g in tabs.groups {
			h = mix(h, u64(g.id))
			h = mix(h, u64(g.color_index))
			h = mix(h, u64(_tb_group_urgent_status(tabs, mux, g.id)))
			for b in transmute([]u8)tabs_feat.group_name(&g) do h = mix(h, u64(b))
		}
		h = mix(h, u64(len(tabs.entries)))
		_, active := tabs_feat.tabs_manager_get_active(tabs)
		active_gid := active.group_id if active != nil else u32(0)
		for &tab, i in tabs.entries {
			h = mix(h, u64(tab.id))
			h = mix(h, u64(tab.group_id))
			if tab.group_id == active_gid {
				facts := app_tab_facts(&tab, mux)
				h = mix(h, u64(_tb_tab_status(facts, i == tabs.active_idx)) | (u64(facts.progress.state) << 8) | (u64(facts.progress.value) << 16))
				title := tab_peer_display_title(tabs, mux, clients, i)
				h = mix(h, u64(len(title)))
				for b in transmute([]u8)title do h = mix(h, u64(b))
				sess := tab_session(mux, &tab)
				icon := program_icon_ref(icons, sess)
				h = mix(h, icon.key)
				h = mix(h, u64(icon.version))
				letter_buf: [utf8.UTF_MAX]u8
				for b in transmute([]u8)_tb_tab_letter(sess, &letter_buf) do h = mix(h, u64(b))
				h = mix(h, u64(session_ref_of(clients, sess).id))
			}
		}
	}
	if reg != nil {
		h = mix(h, u64(len(reg.entries)))
		for &e in reg.entries {
			h = mix(h, u64(e.id))
			h = mix(h, u64(e.state) | (u64(1 if e.attention else 0) << 8) | (u64(e.elapsed_s) << 16))
			for b in transmute([]u8)overview_session_label(&e) do h = mix(h, u64(b))
		}
	}
	return h
}
