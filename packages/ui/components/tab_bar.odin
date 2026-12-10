package ui_components

import ui ".."

SINGLE_TITLE_GAP      :: f32(8.0)
SINGLE_TITLE_MIN_NAME :: f32(48.0)

@(private = "file")
_is_floating_phase :: proc(phase: Tab_Drag_Phase) -> bool {
	return phase == .Reorder || phase == .Dock_Split || phase == .Detach_Window || phase == .Fly_Back
}

@(private = "file")
_is_single_title_mode :: proc(props: Tab_Bar_Props, count: int) -> bool {
	if count != 1 do return false
	if props.tabs[0].renaming do return false
	if _is_floating_phase(props.drag.phase) || props.drag.drop_animating do return false
	_, in_group := _tab_group_color(props.groups, 0, count)
	return !in_group
}

// tab_item_bg_color selects the card fill for a tab: active/dragged tabs inside a group use the
// group tint at alpha 0.24; ungrouped, hovered and inactive tabs keep the standard tokens.
tab_item_bg_color :: proc(is_active_like, is_hovered, in_group: bool, group_color: [4]f32) -> [4]f32 {
	if is_active_like {
		if in_group {
			return {group_color[0], group_color[1], group_color[2], GROUP_ACTIVE_TAB_BG_ALPHA}
		}
		return ui.COLOR_TAB_ACTIVE_BG
	}
	if is_hovered do return ui.COLOR_TAB_HOVER_BG
	return ui.COLOR_TAB_INACTIVE_BG
}

@(private = "file")
_tab_group_color :: proc(groups: []Group_Label_Props, tab_idx, count: int) -> ([4]f32, bool) {
	for p in groups {
		if p.first_tab < 0 || p.first_tab >= count do continue
		last := min(max(p.first_tab, p.last_tab), count - 1)
		if tab_idx >= p.first_tab && tab_idx <= last {
			return p.color, true
		}
	}
	return {}, false
}

@(private = "file")
_push_tab_scene :: proc(scene: ^ui.Ui_Scene, item: Resolved_Tab_Item, progress_parent: ui.Ui_Box, interactive: bool) {
	if scene == nil || item.presentation == .Hidden do return
	if interactive {
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
			kind   = .Tab_Item,
			index  = item.index,
			id     = item.id,
			box    = item.card_box,
			cursor = .Pointer,
		})
		if item.show_close {
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
				kind   = .Tab_Close,
				index  = item.index,
				id     = item.id,
				box    = item.close_box,
				cursor = .Pointer,
			})
		}
	}

	ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
		kind  = .Tab_Item,
		index = item.index,
		id    = item.id,
		box   = item.card_box,
	})
	tab_push_child_visuals(scene, item, progress_parent)
}

@(private = "file")
_resolve_single_title :: proc(
	scene: ^ui.Ui_Scene,
	res: ^Resolved_Tab_Bar,
	props: Tab_Bar_Props,
	s, strip_x, strip_end_x: f32,
) {
	tab := props.tabs[0]
	item := Resolved_Tab_Item{
		index = 0,
		id    = tab.id,
	}

	if tab.progress.state != .None {
		bar_copy := res.bar_box
		item.progress_box = ui.box_cut_bottom(&bar_copy, 2.0 * s)
		item.progress_fill_w = tab_progress_fill_width(tab.progress, ui.box_rect(item.progress_box)[2])
	}

	avail_w := max(f32(0), strip_end_x - strip_x)
	if avail_w <= 2.0 * s {
		item.presentation = .Hidden
		res.items[0] = item
		return
	}

	gap := SINGLE_TITLE_GAP * s
	disp := tab_status_display(tab.status, tab.progress, tab.unread, tab.blocked)
	has_glyph := disp.glyph != .None
	glyph_w := GROUP_LABEL_GLYPH * s if has_glyph else f32(0)

	title := tab.title if len(tab.title) > 0 else "Shell"
	name_nat_w := measure_text(props.measure, title, ui.FONT_CHROME_BODY * s)
	min_name_w := min(name_nat_w, SINGLE_TITLE_MIN_NAME * s)

	has_where := len(tab.cwd) > 0
	where_nat_w := measure_text(props.measure, tab.cwd, ui.FONT_CHROME_META * s) if has_where else f32(0)

	has_word := has_glyph && len(disp.word) > 0
	word_nat_w := measure_text(props.measure, disp.word, ui.FONT_CHROME_META * s) if has_word else f32(0)

	glyph_part := (glyph_w + gap) if has_glyph else f32(0)
	where_part := (gap + where_nat_w) if has_where else f32(0)
	word_part := (gap + word_nat_w) if has_word else f32(0)

	show_glyph := has_glyph
	show_where := has_where
	show_word := has_word
	name_w := name_nat_w

	// Fit priority: full -> truncate name first -> drop "where" -> drop status word -> drop glyph.
	if glyph_part + name_nat_w + where_part + word_part <= avail_w {
		name_w = name_nat_w
	} else if avail_w - (glyph_part + where_part + word_part) >= min_name_w {
		name_w = avail_w - (glyph_part + where_part + word_part)
	} else if avail_w - (glyph_part + word_part) >= min_name_w {
		show_where = false
		name_w = min(name_nat_w, avail_w - (glyph_part + word_part))
	} else if avail_w - glyph_part >= min_name_w {
		show_where = false
		show_word = false
		name_w = min(name_nat_w, avail_w - glyph_part)
	} else {
		show_glyph = false
		show_where = false
		show_word = false
		name_w = min(name_nat_w, avail_w)
	}

	total_w := name_w
	if show_glyph do total_w += glyph_w + gap
	if show_where do total_w += gap + where_nat_w
	if show_word do total_w += gap + word_nat_w
	total_w = min(total_w, avail_w)

	ideal_x := (props.screen_w - total_w) * 0.5
	group_x := clamp(ideal_x, strip_x, max(strip_x, strip_end_x - total_w))

	item.presentation = .Single_Title
	item.card_box = ui.box_from_rect({group_x, res.tab_y, total_w, res.tab_h})

	inner := item.card_box
	if show_glyph {
		g_slot := ui.box_cut_left(&inner, glyph_w, gap)
		item.glyph_box = ui.box_center_y(g_slot, glyph_w)
		item.show_glyph = true
		item.status_glyph = disp.glyph
		item.status_color = disp.color
	}
	if name_w > 0 {
		next_gap := gap if (show_where || show_word) else f32(0)
		t_slot := ui.box_cut_left(&inner, name_w, next_gap)
		item.title_box = ui.box_center_y(t_slot, ui.FONT_CHROME_BODY * s)
	}
	if show_where {
		next_gap := gap if show_word else f32(0)
		w_slot := ui.box_cut_left(&inner, where_nat_w, next_gap)
		item.where_box = ui.box_center_y(w_slot, ui.FONT_CHROME_META * s)
		item.show_where = true
	}
	if show_word {
		s_slot := ui.box_cut_left(&inner, word_nat_w, 0)
		item.status_box = ui.box_center_y(s_slot, ui.FONT_CHROME_META * s)
		item.show_status_word = true
		item.status_word = disp.word
		item.status_color = disp.color
	}

	res.items[0] = item
	_push_tab_scene(scene, item, res.bar_box, props.interactive)
}

tab_bar_resolve :: proc(scene: ^ui.Ui_Scene, props: Tab_Bar_Props) -> Resolved_Tab_Bar {
	if props.alpha <= 0.001 || props.bar_h <= 0 || props.screen_w <= 0 do return {}

	s := max(f32(1.0), props.scale)
	tab_h := TAB_BAR_ITEM_H * s
	tab_y := (props.bar_h - tab_h) * 0.5 + props.offset_y
	tab_w := TAB_BAR_ITEM_W * s
	tab_gap := TAB_BAR_ITEM_GAP * s
	btn_w := tab_h
	right_margin := max(8.0 * s, props.window_margin)
	left_pad := right_margin if props.is_fullscreen else (props.traffic_clearance + 6.0 * s)
	pill_w := status_pill_width(props.pill_label, s, props.measure)

	bar_box := ui.box_from_rect({0, props.offset_y, props.screen_w, props.bar_h})
	row_box := ui.box_from_rect({0, tab_y, props.screen_w, tab_h})
	_ = ui.box_cut_right(&row_box, right_margin)
	overview_box := ui.box_cut_right(&row_box, btn_w, 6.0 * s)
	new_tab_box := ui.box_cut_right(&row_box, btn_w, 8.0 * s)

	pill_box: ui.Ui_Box
	if pill_w > 0 {
		pill_box = ui.box_cut_right(&row_box, pill_w, 8.0 * s)
	}
	_ = ui.box_cut_left(&row_box, left_pad)
	strip_box := row_box

	strip_r := ui.box_rect(strip_box)
	strip_x := strip_r[0]
	strip_end_x := strip_r[0] + strip_r[2]

	count := min(len(props.tabs), MAX_RESOLVED_TABS)
	floating_idx := props.drag.tab_idx if (_is_floating_phase(props.drag.phase) && props.drag.tab_idx >= 0 && props.drag.tab_idx < count) else -1

	single_mode := _is_single_title_mode(props, count)

	res := Resolved_Tab_Bar{
		bar_box           = bar_box,
		strip_box         = strip_box,
		overview_box      = overview_box,
		new_tab_box       = new_tab_box,
		pill_box          = pill_box,
		tab_y             = tab_y,
		tab_h             = tab_h,
		tab_w             = tab_w,
		tab_gap           = tab_gap,
		item_count        = count,
		floating_idx      = floating_idx,
		close_tooltip_idx = -1,
		hover_tooltip_idx = -1,
		single_mode       = single_mode,
		visible           = true,
	}
	if !single_mode {
		group_leads(props.groups, count, s, props.measure, &res.leads)
	}

	if scene != nil && props.interactive {
		bg_hit := ui.box_from_rect({0, max(f32(0), props.offset_y), props.screen_w, max(f32(0), props.bar_h + min(f32(0), props.offset_y))})
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
			kind   = .Tab_Bar_Background,
			box    = bg_hit,
			cursor = .Default,
		})
	}

	if single_mode {
		_resolve_single_title(scene, &res, props, s, strip_x, strip_end_x)
	} else {
		group_trays_resolve(scene, &res, props, s, strip_x, strip_end_x)

		for i in 0..<count {
			tab := props.tabs[i]
			drop_lit := props.drag.drop_animating && i == props.drag.drop_tab_idx
			is_dragged := (i == floating_idx)
			is_hovered := tab.hovered || tab.close_hovered || is_dragged
			group_col, in_group := _tab_group_color(props.groups, i, count)
			item := Resolved_Tab_Item{
				index            = i,
				id               = tab.id,
				is_dragged       = is_dragged,
				is_hovered       = is_hovered,
				is_close_hovered = tab.close_hovered && !is_dragged,
				bg_color         = tab_item_bg_color(tab.active || is_dragged || drop_lit, is_hovered, in_group, group_col),
			}

			if i == floating_idx {
				item.presentation = .Floating
				fx := props.drag.card_x
				fy := props.drag.card_y
				if props.drag.phase == .Reorder {
					fy = tab_y
					max_fx := max(strip_x, strip_end_x - tab_w)
					fx = clamp(fx, strip_x, max_fx)
				}
				item.card_box = ui.box_from_rect({fx, fy, tab_w, tab_h})
			} else {
				slot_x := strip_x + f32(i) * (tab_w + tab_gap) + res.leads[i] - props.scroll_offset + tab.slot_offset_x
				if props.drag.drop_animating && i == props.drag.drop_tab_idx {
					slot_x += props.drag.drop_offset_x
				}
				draw_x := max(strip_x, slot_x)
				draw_r := min(strip_end_x, slot_x + tab_w)
				draw_w := draw_r - draw_x
				if draw_w <= 2.0 * s {
					item.presentation = .Hidden
					res.items[i] = item
					continue
				}
				item.presentation = .In_Strip
				item.card_box = ui.box_from_rect({draw_x, tab_y, draw_w, tab_h})
			}

			tab_cut_card_children(&item, tab, props.drag, props.cmd_held, s, tab_h, props.measure)
			if item.show_close && item.is_close_hovered {
				res.close_tooltip_idx = i
			} else if item.is_hovered && len(tab.tooltip) > 0 && !item.is_dragged {
				res.hover_tooltip_idx = i
			}
			res.items[i] = item

			if item.presentation == .In_Strip {
				_push_tab_scene(scene, item, item.card_box, props.interactive)
			}
		}

		group_labels_resolve(scene, &res, props, s, strip_x, strip_end_x)
	}

	if scene != nil && props.interactive {
		if ui.box_rect(overview_box)[0] > strip_x {
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{kind = .Tab_Overview, box = overview_box, cursor = .Pointer})
		}
		if ui.box_rect(new_tab_box)[0] > strip_x {
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{kind = .Tab_New, box = new_tab_box, cursor = .Pointer})
		}
		if pill_w > 0 {
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{kind = .Session_Pill, box = pill_box, cursor = .Pointer})
		}
	}

	if !single_mode && floating_idx >= 0 {
		floating := res.items[floating_idx]
		_push_tab_scene(scene, floating, floating.card_box, props.interactive)
	}

	return res
}
