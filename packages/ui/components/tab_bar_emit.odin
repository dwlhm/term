package ui_components

import ui ".."
import dl "../draw_list"

@(private = "file")
_emit_status_glyph :: proc(draw_list: ^dl.Ui_Draw_List, glyph_r: [4]f32, glyph: Tab_Status_Glyph, color: [4]f32, s, alpha: f32) {
	switch glyph {
	case .None:
	case .Dot:  status_glyph_dot_emit(draw_list, glyph_r, color, s, alpha)
	case .Bell: status_glyph_bell_emit(draw_list, glyph_r, s, alpha)
	}
}

@(private = "file")
_emit_tab_progress :: proc(draw_list: ^dl.Ui_Draw_List, progress_box: ui.Ui_Box, fill_w: f32, state: Tab_Progress_State, alpha: f32, rounded: bool) {
	pr := ui.box_rect(progress_box)
	if state == .None || pr[2] <= 0 || pr[3] <= 0 do return
	rad := pr[3] * 0.5 if rounded else f32(0)
	dl.ui_draw_rounded_rect(draw_list, pr, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_FAINT, 0.35 * alpha), rad)
	if fill_w > 0 {
		fill_col := tab_progress_color(state)
		dl.ui_draw_rounded_rect(draw_list, {pr[0], pr[1], fill_w, pr[3]}, ui.color_with_alpha(fill_col, alpha), rad)
	}
}

@(private = "file")
_emit_single_title :: proc(draw_list: ^dl.Ui_Draw_List, item: Resolved_Tab_Item, tab: Tab_Item_Props, props: Tab_Bar_Props) {
	s := max(f32(1.0), props.scale)
	alpha := clamp(props.alpha, f32(0.0), f32(1.0))

	if item.show_glyph && item.status_glyph != .None {
		gr := ui.box_rect(item.glyph_box)
		if gr[2] > 0 && gr[3] > 0 {
			_emit_status_glyph(draw_list, gr, item.status_glyph, item.status_color, s, alpha)
		}
	}

	tr := ui.box_rect(item.title_box)
	if tr[2] > 0 {
		title := tab.title if len(tab.title) > 0 else "Shell"
		tclip := [4]f32{tr[0], tr[1], tr[0] + tr[2], tr[1] + tr[3]}
		dl.ui_draw_text_bold(draw_list, tr, title, ui.color_with_alpha(ui.COLOR_TAB_TEXT_ACTIVE, alpha), tclip)
	}

	if item.show_where && len(tab.cwd) > 0 {
		wr := ui.box_rect(item.where_box)
		if wr[2] > 0 {
			wclip := [4]f32{wr[0], wr[1], wr[0] + wr[2], wr[1] + wr[3]}
			dl.ui_draw_text(draw_list, wr, tab.cwd, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, alpha), wclip)
		}
	}

	if item.show_status_word && len(item.status_word) > 0 {
		sr := ui.box_rect(item.status_box)
		if sr[2] > 0 {
			sclip := [4]f32{sr[0], sr[1], sr[0] + sr[2], sr[1] + sr[3]}
			dl.ui_draw_text(draw_list, sr, item.status_word, ui.color_with_alpha(item.status_color, alpha), sclip)
		}
	}

	_emit_tab_progress(draw_list, item.progress_box, item.progress_fill_w, tab.progress.state, alpha, false)
}

@(private = "file")
_emit_tab_close :: proc(draw_list: ^dl.Ui_Draw_List, close_box: ui.Ui_Box, s, alpha: f32, is_active, is_close_hovered: bool, measure: Text_Measure) {
	close_r := ui.box_rect(close_box)
	if is_close_hovered {
		dl.ui_draw_rounded_rect(draw_list, close_r, ui.color_with_alpha(ui.COLOR_CHROME_HOVER, alpha), close_r[2] * 0.5)
	}
	close_col := ui.COLOR_TAB_TEXT_ACTIVE if (is_close_hovered || is_active) else ui.COLOR_TAB_TEXT_INACT
	close_h := 12.0 * s
	close_w := measure_text(measure, "✕", close_h)
	cx := close_r[0] + (close_r[2] - close_w) * 0.5
	cy := close_r[1] + (close_r[3] - close_h) * 0.5
	dl.ui_draw_text(draw_list, {cx, cy, close_w + 4.0 * s, close_h}, "✕", ui.color_with_alpha(close_col, alpha))
}

@(private = "file")
_emit_tab_card :: proc(draw_list: ^dl.Ui_Draw_List, item: Resolved_Tab_Item, tab: Tab_Item_Props, props: Tab_Bar_Props) {
	if item.presentation == .Hidden do return
	s := max(f32(1.0), props.scale)
	alpha := clamp(props.alpha, f32(0.0), f32(1.0))
	cr := ui.box_rect(item.card_box)
	radius := ui.RADIUS_MD * s
	lift := clamp(props.drag.lift, f32(0.0), f32(1.0))

	if item.presentation == .Floating && (lift > 0.01 || props.drag.phase == .Dock_Split || props.drag.phase == .Detach_Window) {
		shadow_y := cr[1] + (2.0 + 3.0 * lift) * s
		blur := (8.0 + 6.0 * lift) * s
		shadow_col := ui.color_with_alpha(ui.COLOR_CHROME_SHADOW, 0.55 * max(lift, f32(0.45)) * alpha)
		dl.ui_draw_shadow(draw_list, {cr[0], shadow_y, cr[2], cr[3]}, shadow_col, radius, {}, blur)
	}

	bg := item.bg_color
	if bg[3] > 0.001 {
		dl.ui_draw_rounded_rect(draw_list, cr, ui.color_with_alpha(bg, alpha), radius)
	}

	if item.show_keycap {
		kr := ui.box_rect(item.keycap_box)
		keycap_emit(draw_list, kr, tab.keycap, 10.0 * s, s, alpha, props.measure)
	}

	if item.show_icon {
		ir := ui.box_rect(item.icon_box)
		dl.ui_draw_rounded_rect(draw_list, ir, ui.color_with_alpha(ui.COLOR_CHROME_RAISED, alpha), ui.RADIUS_SM * s)
		gh := 10.0 * s
		gw := measure_text(props.measure, tab.icon, gh)
		gx := ir[0] + (ir[2] - gw) * 0.5
		gy := ir[1] + (ir[3] - gh) * 0.5
		icol := ui.COLOR_TAB_TEXT_ACTIVE if tab.active else (ui.COLOR_TAB_TEXT_HOVER if item.is_hovered else ui.COLOR_CHROME_TEXT_MUTED)
		dl.ui_draw_text(draw_list, {gx, gy, gw + 2.0 * s, gh}, tab.icon, ui.color_with_alpha(icol, alpha))
	}

	clip_rect := [4]f32{cr[0], cr[1], cr[0] + cr[2], cr[1] + cr[3]}
	tr := ui.box_rect(item.title_box)
	if tr[2] > 8.0 * s {
		if tab.renaming {
			text_input_emit(draw_list, Text_Input_Props{
				box        = item.title_box,
				text       = tab.rename_text,
				cursor     = tab.rename_cursor,
				sel_start  = tab.rename_sel_start,
				sel_end    = tab.rename_sel_end,
				has_sel    = tab.rename_has_sel,
				font_h     = ui.FONT_CHROME_BODY * s,
				scale      = s,
				alpha      = alpha,
				text_color = ui.COLOR_TAB_TEXT_ACTIVE,
				clip_rect  = clip_rect,
				measure    = props.measure,
			})
		} else {
			title := tab.title if len(tab.title) > 0 else "Shell"
			txt_col := ui.COLOR_TAB_TEXT_ACTIVE if tab.active else (ui.COLOR_TAB_TEXT_HOVER if item.is_hovered else ui.COLOR_TAB_TEXT_INACT)
			col := ui.color_with_alpha(txt_col, alpha)
			if tab.active {
				dl.ui_draw_text_bold(draw_list, tr, title, col, clip_rect)
			} else {
				dl.ui_draw_text(draw_list, tr, title, col, clip_rect)
			}
		}
	}

	sr := ui.box_rect(item.status_box)
	if item.status_glyph != .None && sr[2] > 0 {
		gh := GROUP_LABEL_GLYPH * s
		glyph_r := [4]f32{sr[0], sr[1] + (sr[3] - gh) * 0.5, gh, gh}
		_emit_status_glyph(draw_list, glyph_r, item.status_glyph, item.status_color, s, alpha)
		if item.show_status_word && len(item.status_word) > 0 {
			wx := sr[0] + gh + GROUP_LABEL_GAP * s
			ww := max(f32(0), sr[2] - gh - GROUP_LABEL_GAP * s)
			dl.ui_draw_text(draw_list, {wx, sr[1], ww, sr[3]}, item.status_word, ui.color_with_alpha(item.status_color, alpha), clip_rect)
		}
	}

	_emit_tab_progress(draw_list, item.progress_box, item.progress_fill_w, tab.progress.state, alpha, true)

	if item.show_close {
		_emit_tab_close(draw_list, item.close_box, s, alpha, tab.active, item.is_close_hovered, props.measure)
	}
	if item.show_badge {
		tab_emit_badge(draw_list, item.badge_box, props.drag, s, alpha)
	}
}

@(private = "file")
_emit_plus_button :: proc(draw_list: ^dl.Ui_Draw_List, box: ui.Ui_Box, strip_x, scale, alpha: f32, hovered: bool) {
	r := ui.box_rect(box)
	if r[0] <= strip_x do return
	bg := ui.COLOR_TAB_HOVER_BG if hovered else ui.COLOR_TAB_INACTIVE_BG
	if bg[3] > 0.001 {
		dl.ui_draw_rounded_rect(draw_list, r, ui.color_with_alpha(bg, alpha), ui.RADIUS_MD * scale)
	}
	col := ui.color_with_alpha(ui.COLOR_TAB_TEXT_ACTIVE if hovered else ui.COLOR_TAB_TEXT_INACT, alpha)
	arm, str := 9.0 * scale, 1.5 * scale
	dl.ui_draw_rounded_rect(draw_list, {r[0] + (r[2] - arm) * 0.5, r[1] + (r[3] - str) * 0.5, arm, str}, col, str * 0.5)
	dl.ui_draw_rounded_rect(draw_list, {r[0] + (r[2] - str) * 0.5, r[1] + (r[3] - arm) * 0.5, str, arm}, col, str * 0.5)
}

@(private = "file")
_emit_overview_button :: proc(draw_list: ^dl.Ui_Draw_List, box: ui.Ui_Box, strip_x, scale, alpha: f32, is_open, hovered: bool) {
	r := ui.box_rect(box)
	if r[0] <= strip_x do return
	bg := ui.COLOR_TAB_ACTIVE_BG if is_open else (ui.COLOR_TAB_HOVER_BG if hovered else ui.COLOR_TAB_INACTIVE_BG)
	if bg[3] > 0.001 {
		dl.ui_draw_rounded_rect(draw_list, r, ui.color_with_alpha(bg, alpha), ui.RADIUS_MD * scale)
	}
	sq_s, sq_gap := 3.5 * scale, 2.0 * scale
	tl_x := r[0] + (r[2] - (sq_s * 2.0 + sq_gap)) * 0.5
	tl_y := r[1] + (r[3] - (sq_s * 2.0 + sq_gap)) * 0.5
	col := ui.color_with_alpha(ui.COLOR_TAB_TEXT_ACTIVE if (is_open || hovered) else ui.COLOR_TAB_TEXT_INACT, alpha)
	rad := 0.8 * scale
	dl.ui_draw_rounded_rect(draw_list, {tl_x, tl_y, sq_s, sq_s}, col, rad)
	dl.ui_draw_rounded_rect(draw_list, {tl_x + sq_s + sq_gap, tl_y, sq_s, sq_s}, col, rad)
	dl.ui_draw_rounded_rect(draw_list, {tl_x, tl_y + sq_s + sq_gap, sq_s, sq_s}, col, rad)
	dl.ui_draw_rounded_rect(draw_list, {tl_x + sq_s + sq_gap, tl_y + sq_s + sq_gap, sq_s, sq_s}, col, rad)
}

tab_bar_emit :: proc(draw_list: ^dl.Ui_Draw_List, resolved: ^Resolved_Tab_Bar, props: Tab_Bar_Props) {
	if draw_list == nil || resolved == nil || !resolved.visible do return
	s := max(f32(1.0), props.scale)
	alpha := clamp(props.alpha, f32(0.0), f32(1.0))

	if props.is_fullscreen {
		dl.ui_draw_rounded_rect(
			draw_list,
			{0, props.offset_y, props.screen_w, props.bar_h + 2.0 * s},
			ui.color_with_alpha(ui.COLOR_CHROME_SURFACE, alpha),
			0,
		)
	}

	for i in 0..<resolved.tray_count {
		group_tray_emit(draw_list, resolved.trays[i], s, alpha)
	}
	for i in 0..<resolved.item_count {
		item := resolved.items[i]
		#partial switch item.presentation {
		case .In_Strip:
			_emit_tab_card(draw_list, item, props.tabs[i], props)
		case .Single_Title:
			_emit_single_title(draw_list, item, props.tabs[i], props)
		}
	}
	for i in 0..<resolved.label_count {
		group_label_emit(draw_list, &resolved.labels[i], s, alpha)
	}

	strip_x := ui.box_rect(resolved.strip_box)[0]
	_emit_plus_button(draw_list, resolved.new_tab_box, strip_x, s, alpha, props.new_tab_hovered)
	_emit_overview_button(draw_list, resolved.overview_box, strip_x, s, alpha, props.overview_open, props.overview_hovered)

	if len(props.pill_label) > 0 && ui.box_rect(resolved.pill_box)[2] > 0 {
		status_pill_emit(draw_list, Status_Pill_Props{
			box             = resolved.pill_box,
			label           = props.pill_label,
			attention_count = props.pill_attention,
			busy            = props.pill_busy,
			active          = props.pill_active,
			hovered         = props.pill_hovered,
			scale           = s,
			alpha           = alpha,
			measure         = props.measure,
		})
	}

	if props.drag.preview_alpha > 0.01 && props.drag.preview_rect[2] > 2.0 && props.drag.preview_rect[3] > 2.0 {
		pa := clamp(props.drag.preview_alpha, f32(0.0), f32(1.0))
		pr := props.drag.preview_rect
		dl.ui_draw_shadow(draw_list, pr, ui.color_with_alpha(ui.COLOR_CHROME_SHADOW, 0.35 * pa), ui.RADIUS_MD * s, {}, 12.0 * s)
		fill_col := [4]f32{ui.COLOR_CHROME_ACCENT[0], ui.COLOR_CHROME_ACCENT[1], ui.COLOR_CHROME_ACCENT[2], 0.22 * pa}
		dl.ui_draw_rounded_rect(draw_list, pr, fill_col, ui.RADIUS_MD * s)
	}

	if resolved.floating_idx >= 0 && resolved.floating_idx < resolved.item_count {
		idx := resolved.floating_idx
		_emit_tab_card(draw_list, resolved.items[idx], props.tabs[idx], props)
	}

	if resolved.close_tooltip_idx >= 0 && resolved.close_tooltip_idx < resolved.item_count {
		close_r := ui.box_rect(resolved.items[resolved.close_tooltip_idx].close_box)
		label, shortcut := "Close Tab", props.close_shortcut
		th, pad_x, gap := 13.0 * s, 8.0 * s, 6.0 * s
		lw := measure_text(props.measure, label, th)
		sw := measure_text(props.measure, shortcut, th) if len(shortcut) > 0 else f32(0)
		tip_w := pad_x * 2.0 + lw + ((gap + sw) if len(shortcut) > 0 else f32(0))
		tip_h := 22.0 * s
		margin := max(8.0 * s, props.window_margin)
		tip_x := clamp(close_r[0] + close_r[2] * 0.5 - tip_w * 0.5, margin, max(margin, props.screen_w - margin - tip_w))
		tip_y := resolved.tab_y + resolved.tab_h + 4.0 * s
		dl.ui_draw_rounded_rect(draw_list, {tip_x, tip_y, tip_w, tip_h}, ui.color_with_alpha(ui.COLOR_CHROME_RAISED, alpha), ui.RADIUS_MD * s)
		ty := tip_y + (tip_h - th) * 0.5
		dl.ui_draw_text(draw_list, {tip_x + pad_x, ty, lw + 2.0 * s, th}, label, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, alpha))
		if len(shortcut) > 0 {
			dl.ui_draw_text(draw_list, {tip_x + pad_x + lw + gap, ty, sw + 2.0 * s, th}, shortcut, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, alpha))
		}
	} else if resolved.hover_tooltip_idx >= 0 && resolved.hover_tooltip_idx < resolved.item_count {
		h_idx := resolved.hover_tooltip_idx
		tab := props.tabs[h_idx]
		if len(tab.tooltip) > 0 {
			card_r := ui.box_rect(resolved.items[h_idx].card_box)
			th, pad_x := 12.0 * s, 8.0 * s
			lw := measure_text(props.measure, tab.tooltip, th)
			tip_w, tip_h := pad_x * 2.0 + lw, 22.0 * s
			margin := max(8.0 * s, props.window_margin)
			tip_x := clamp(card_r[0] + card_r[2] * 0.5 - tip_w * 0.5, margin, max(margin, props.screen_w - margin - tip_w))
			tip_y := resolved.tab_y + resolved.tab_h + 4.0 * s
			dl.ui_draw_rounded_rect(draw_list, {tip_x, tip_y, tip_w, tip_h}, ui.color_with_alpha(ui.COLOR_CHROME_RAISED, alpha), ui.RADIUS_MD * s)
			ty := tip_y + (tip_h - th) * 0.5
			dl.ui_draw_text(draw_list, {tip_x + pad_x, ty, lw + 2.0 * s, th}, tab.tooltip, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, alpha))
		}
	}
}
