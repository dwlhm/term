package ui_components

import ui ".."
import dl "../draw_list"
import "../splits"

tab_cut_close_or_badge :: proc(
	item: ^Resolved_Tab_Item,
	tab: Tab_Item_Props,
	drag: Tab_Drag_Props,
	inner: ^ui.Ui_Box,
	s, tab_h: f32,
) {
	is_floating_dock_or_detach := item.presentation == .Floating && (drag.phase == .Dock_Split || drag.phase == .Detach_Window)

	if is_floating_dock_or_detach {
		badge_s := min(20.0 * s, ui.box_rect(inner^)[3])
		_ = ui.box_cut_right(inner, 6.0 * s)
		badge_slot := ui.box_cut_right(inner, badge_s, 4.0 * s)
		item.badge_box = ui.box_center_y(badge_slot, badge_s)
		item.show_badge = ui.box_rect(item.badge_box)[2] > 0 && ui.box_rect(item.badge_box)[3] > 0
	} else {
		pad := 4.0 * s
		close_d := max(f32(0), tab_h - 2.0 * pad)
		can_fit_close := ui.box_rect(item.card_box)[2] >= 44.0 * s && close_d > 0
		item.show_close = can_fit_close && (tab.active || item.is_hovered) && !tab.renaming && !item.is_dragged
		if item.show_close {
			_ = ui.box_cut_right(inner, pad)
			close_slot := ui.box_cut_right(inner, close_d, 4.0 * s)
			item.close_box = ui.box_center_y(close_slot, close_d)
		} else {
			_ = ui.box_cut_right(inner, 8.0 * s)
		}
	}
}

tab_cut_keycap :: proc(
	item: ^Resolved_Tab_Item,
	tab: Tab_Item_Props,
	inner: ^ui.Ui_Box,
	cmd_held: bool,
	s: f32,
) {
	item.show_keycap = cmd_held && len(tab.keycap) > 0
	if item.show_keycap {
		_ = ui.box_cut_left(inner, 6.0 * s)
		kw := 18.0 * s
		kh := 18.0 * s
		if ui.box_rect(inner^)[2] >= kw + 20.0 * s {
			k_slot := ui.box_cut_left(inner, kw, 4.0 * s)
			item.keycap_box = ui.box_center_y(k_slot, kh)
		} else {
			item.show_keycap = false
		}
	} else {
		_ = ui.box_cut_left(inner, 8.0 * s)
	}
}

tab_cut_icon :: proc(
	item: ^Resolved_Tab_Item,
	tab: Tab_Item_Props,
	inner: ^ui.Ui_Box,
	s: f32,
) {
	item.show_icon = len(tab.icon) > 0
	if item.show_icon {
		is := 16.0 * s
		if ui.box_rect(inner^)[2] >= is + 16.0 * s {
			i_slot := ui.box_cut_left(inner, is, 6.0 * s)
			item.icon_box = ui.box_center_y(i_slot, is)
		} else {
			item.show_icon = false
		}
	}
}

tab_cut_status :: proc(
	item: ^Resolved_Tab_Item,
	tab: Tab_Item_Props,
	inner: ^ui.Ui_Box,
	s: f32,
	measure: Text_Measure,
) {
	if tab.status == .Idle do return
	min_title := 48.0 * s
	gap := GROUP_LABEL_GAP * s
	glyph_w := GROUP_LABEL_GLYPH * s
	word := status_word(tab.status)
	word_w := measure_text(measure, word, ui.FONT_CHROME_META * s)
	full_w := glyph_w + gap + word_w
	avail := ui.box_rect(inner^)[2]
	if avail - (full_w + gap) >= min_title {
		slot := ui.box_cut_right(inner, full_w, gap)
		item.status_box = ui.box_center_y(slot, ui.FONT_CHROME_META * s)
		item.show_status_word = true
	} else if avail - (glyph_w + gap) >= min_title {
		slot := ui.box_cut_right(inner, glyph_w, gap)
		item.status_box = ui.box_center_y(slot, glyph_w)
		item.show_status_word = false
	}
}

tab_cut_card_children :: proc(
	item: ^Resolved_Tab_Item,
	tab: Tab_Item_Props,
	drag: Tab_Drag_Props,
	cmd_held: bool,
	s, tab_h: f32,
	measure: Text_Measure,
) {
	inner := item.card_box
	tab_cut_close_or_badge(item, tab, drag, &inner, s, tab_h)
	tab_cut_status(item, tab, &inner, s, measure)
	tab_cut_keycap(item, tab, &inner, cmd_held, s)
	tab_cut_icon(item, tab, &inner, s)
	th := ui.FONT_CHROME_BODY * s
	item.title_box = ui.box_center_y(inner, th)
}

@(private = "file")
_push_child_visual :: proc(scene: ^ui.Ui_Scene, item: Resolved_Tab_Item, box: ui.Ui_Box, kind: ui.Ui_Target_Kind = .None) {
	ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
		kind       = kind,
		index      = item.index,
		id         = item.id,
		box        = box,
		parent_box = item.card_box,
		has_parent = true,
	})
}

tab_push_child_visuals :: proc(scene: ^ui.Ui_Scene, item: Resolved_Tab_Item) {
	if item.show_keycap && ui.box_rect(item.keycap_box)[2] > 0 {
		_push_child_visual(scene, item, item.keycap_box)
	}
	if item.show_icon && ui.box_rect(item.icon_box)[2] > 0 {
		_push_child_visual(scene, item, item.icon_box)
	}
	if ui.box_rect(item.title_box)[2] > 0 {
		_push_child_visual(scene, item, item.title_box)
	}
	if ui.box_rect(item.status_box)[2] > 0 {
		_push_child_visual(scene, item, item.status_box)
	}
	if item.show_close {
		_push_child_visual(scene, item, item.close_box, .Tab_Close)
	}
	if item.show_badge {
		_push_child_visual(scene, item, item.badge_box)
	}
}

tab_emit_split_badge :: proc(draw_list: ^dl.Ui_Draw_List, rect: [4]f32, zone: splits.Split_Drop_Zone, s, alpha: f32) {
	dl.ui_draw_rounded_rect(draw_list, rect, ui.color_with_alpha(ui.COLOR_CHROME_RAISED, alpha), ui.RADIUS_SM * s)
	ix := rect[0] + 3.0 * s
	iy := rect[1] + 3.0 * s
	iw := rect[2] - 6.0 * s
	ih := rect[3] - 6.0 * s
	gap := 1.5 * s
	hw := max(f32(0.0), (iw - gap) * 0.5)
	hh := max(f32(0.0), (ih - gap) * 0.5)
	act := ui.color_with_alpha(ui.COLOR_CHROME_ACCENT, alpha)
	inact := ui.color_with_alpha(ui.COLOR_CHROME_TEXT_FAINT, 0.5 * alpha)

	if zone == .Left || zone == .Right {
		dl.ui_draw_rounded_rect(draw_list, {ix, iy, hw, ih}, act if zone == .Left else inact, 1.5 * s)
		dl.ui_draw_rounded_rect(draw_list, {ix + hw + gap, iy, hw, ih}, act if zone == .Right else inact, 1.5 * s)
	} else if zone == .Top || zone == .Bottom {
		dl.ui_draw_rounded_rect(draw_list, {ix, iy, iw, hh}, act if zone == .Top else inact, 1.5 * s)
		dl.ui_draw_rounded_rect(draw_list, {ix, iy + hh + gap, iw, hh}, act if zone == .Bottom else inact, 1.5 * s)
	}
}

tab_emit_detach_badge :: proc(draw_list: ^dl.Ui_Draw_List, rect: [4]f32, s, alpha: f32) {
	dl.ui_draw_rounded_rect(draw_list, rect, ui.color_with_alpha(ui.COLOR_CHROME_RAISED, alpha), ui.RADIUS_SM * s)
	back_col := ui.color_with_alpha(ui.COLOR_CHROME_TEXT_FAINT, 0.6 * alpha)
	front_col := ui.color_with_alpha(ui.COLOR_CHROME_ACCENT, alpha)
	dl.ui_draw_rounded_rect(draw_list, {rect[0] + 3.5 * s, rect[1] + 3.5 * s, 10.0 * s, 8.0 * s}, back_col, 1.5 * s)
	dl.ui_draw_rounded_rect(draw_list, {rect[0] + 6.5 * s, rect[1] + 6.5 * s, 10.0 * s, 8.0 * s}, front_col, 1.5 * s)
	dl.ui_draw_rounded_rect(draw_list, {rect[0] + 8.0 * s, rect[1] + 8.0 * s, 3.0 * s, 1.5 * s}, ui.color_with_alpha(ui.COLOR_WINDOW_BG, alpha), 0.5 * s)
}

tab_emit_badge :: proc(draw_list: ^dl.Ui_Draw_List, badge_box: ui.Ui_Box, drag: Tab_Drag_Props, s, alpha: f32) {
	br := ui.box_rect(badge_box)
	if drag.phase == .Dock_Split {
		tab_emit_split_badge(draw_list, br, drag.drop_zone, s, alpha)
	} else if drag.phase == .Detach_Window {
		tab_emit_detach_badge(draw_list, br, s, alpha)
	}
}
