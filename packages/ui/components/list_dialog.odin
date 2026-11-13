package ui_components

import ui ".."
import dl "../draw_list"

List_Dialog_Row :: struct {
	index:       int,
	title:       string,
	detail:      string,
	badge:       string,
	badge_color: [4]f32,
	selected:    bool,
	hovered:     bool,
}

List_Dialog_Button :: struct {
	label: string,
	kind:  Button_Kind,
}

List_Dialog_Props :: struct {
	screen_w: f32,
	screen_h: f32,
	scale:    f32,
	anim:     Modal_Anim,
	title:    string,
	subtitle: string,
	rows:     []List_Dialog_Row,
	buttons:  []List_Dialog_Button,
	hints:    [][2]string,
	measure:  Text_Measure,
}

Resolved_List_Dialog_Row :: struct {
	index:     int,
	row_box:   ui.Ui_Box,
	badge_box: ui.Ui_Box,
	title_box: ui.Ui_Box,
}

Resolved_List_Dialog :: struct {
	visible:      bool,
	ease:         f32,
	modal_box:    ui.Ui_Box,
	header_box:   ui.Ui_Box,
	footer_box:   ui.Ui_Box,
	rows:         [MAX_LIST_DIALOG_ROWS]Resolved_List_Dialog_Row,
	row_count:    int,
	button_boxes: [MAX_LIST_DIALOG_BUTTONS]ui.Ui_Box,
	button_count: int,
}

list_dialog_resolve :: proc(scene: ^ui.Ui_Scene, props: List_Dialog_Props) -> Resolved_List_Dialog {
	if !modal_anim_shown(props.anim) do return {}
	s := max(f32(1.0), props.scale)
	e := modal_ease(props.anim.t)
	row_count := min(len(props.rows), MAX_LIST_DIALOG_ROWS)
	btn_count := min(len(props.buttons), MAX_LIST_DIALOG_BUTTONS)

	mw := min(580.0 * s, max(f32(160.0), props.screen_w - 32.0 * s))
	mh := 72.0 * s + f32(row_count) * 52.0 * s + 8.0 * s + 56.0 * s
	mx := (props.screen_w - mw) * 0.5
	my := max(72.0 * s, props.screen_h * 0.2) + (1.0 - e) * 8.0 * s

	modal_box := ui.box_from_rect({mx, my, mw, mh})
	work := modal_box
	header_box := ui.box_cut_top(&work, 72.0 * s)
	footer_box := ui.box_cut_bottom(&work, 56.0 * s)

	res := Resolved_List_Dialog{
		visible      = true,
		ease         = e,
		modal_box    = modal_box,
		header_box   = header_box,
		footer_box   = footer_box,
		row_count    = row_count,
		button_count = btn_count,
	}

	if scene != nil {
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
			kind        = .Modal_Backdrop,
			box         = ui.box_root(props.screen_w, props.screen_h),
			cursor      = .Default,
			is_backdrop = true,
		})
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
			kind = .None,
			box  = modal_box,
		})
	}

	list_area := ui.box_inset(work, 6.0 * s, 0)
	for k in 0..<row_count {
		row := props.rows[k]
		row_slot := ui.box_cut_top(&list_area, 48.0 * s, 4.0 * s)

		row_inner := row_slot
		_ = ui.box_cut_right(&row_inner, 12.0 * s)
		ch_h := ui.FONT_CHROME_META * s
		cw := measure_text(props.measure, row.badge, ch_h) + 20.0 * s
		badge_slot := ui.box_cut_right(&row_inner, cw, 10.0 * s)
		badge_box := ui.box_center_y(badge_slot, 26.0 * s)
		_ = ui.box_cut_left(&row_inner, 30.0 * s)
		title_box := row_inner

		res.rows[k] = Resolved_List_Dialog_Row{
			index     = row.index,
			row_box   = row_slot,
			badge_box = badge_box,
			title_box = title_box,
		}

		if scene != nil {
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
				kind   = .Modal_Row,
				index  = row.index,
				box    = row_slot,
				cursor = .Pointer,
			})
			ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
				kind       = .Modal_Row,
				index      = row.index,
				box        = row_slot,
				parent_box = modal_box,
				has_parent = true,
			})
			ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
				kind       = .None,
				index      = row.index,
				box        = badge_box,
				parent_box = row_slot,
				has_parent = true,
			})
			ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
				kind       = .None,
				index      = row.index,
				box        = title_box,
				parent_box = row_slot,
				has_parent = true,
			})
		}
	}

	footer_inner := ui.box_inset(footer_box, 6.0 * s, 12.0 * s)
	for bi := btn_count - 1; bi >= 0; bi -= 1 {
		b := props.buttons[bi]
		bw := button_width(props.measure, b.label, s)
		res.button_boxes[bi] = ui.box_cut_right(&footer_inner, bw, 8.0 * s)
	}
	for bi in 0..<btn_count {
		b := props.buttons[bi]
		if scene != nil {
			button_resolve(scene, Button_Props{
				box         = res.button_boxes[bi],
				parent_box  = modal_box,
				has_parent  = true,
				label       = b.label,
				kind        = b.kind,
				scale       = s,
				alpha       = e,
				measure     = props.measure,
				target_kind = .Modal_Button,
				index       = bi,
			})
		}
	}

	return res
}

list_dialog_emit :: proc(draw_list: ^dl.Ui_Draw_List, resolved: Resolved_List_Dialog, props: List_Dialog_Props) {
	if draw_list == nil || !resolved.visible do return
	s := max(f32(1.0), props.scale)
	e := resolved.ease

	modal_frame_emit(draw_list, props.screen_w, props.screen_h, resolved.modal_box, s, e)

	hr := ui.box_rect(resolved.header_box)
	hx := hr[0] + 20.0 * s
	hw := max(f32(0), hr[2] - 40.0 * s)
	dl.ui_draw_text_bold(draw_list, {hx, hr[1] + 16.0 * s, hw, ui.FONT_CHROME_TITLE * s}, props.title, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, e))
	if len(props.subtitle) > 0 {
		dl.ui_draw_text(draw_list, {hx, hr[1] + 40.0 * s, hw, ui.FONT_CHROME_BODY * s}, props.subtitle, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, e))
	}

	for k in 0..<resolved.row_count {
		row := props.rows[k]
		rr_item := resolved.rows[k]
		r := ui.box_rect(rr_item.row_box)
		if row.selected {
			dl.ui_draw_rounded_rect(draw_list, r, ui.color_with_alpha(ui.COLOR_CHROME_ACCENT_SOFT, e), ui.RADIUS_MD * s)
		} else if row.hovered {
			dl.ui_draw_rounded_rect(draw_list, r, ui.color_with_alpha(ui.COLOR_CHROME_HOVER, e), ui.RADIUS_MD * s)
		}

		cr := ui.box_rect(rr_item.badge_box)
		ch_h := ui.FONT_CHROME_META * s
		dl.ui_draw_rounded_rect(draw_list, cr, ui.color_with_alpha(ui.COLOR_CHROME_KEYCAP_BG, e), ui.RADIUS_MD * s)
		dl.ui_draw_text(
			draw_list,
			{cr[0] + 10.0 * s, cr[1] + (cr[3] - ch_h) * 0.5, max(f32(0), cr[2] - 20.0 * s), ch_h},
			row.badge,
			ui.color_with_alpha(row.badge_color, e),
		)

		dl.ui_draw_rounded_rect(draw_list, {r[0] + 14.0 * s, r[1] + 11.5 * s, 7.0 * s, 7.0 * s}, ui.color_with_alpha(ui.COLOR_CHROME_ACCENT, e), ui.RADIUS_SM * s)
		tr := ui.box_rect(rr_item.title_box)
		title := row.title if len(row.title) > 0 else "program"
		dl.ui_draw_text(draw_list, {tr[0], r[1] + 6.5 * s, tr[2], ui.FONT_CHROME_BODY * s}, title, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, e))
		if len(row.detail) > 0 {
			dl.ui_draw_text(draw_list, {tr[0], r[1] + 25.5 * s, tr[2], ui.FONT_CHROME_META * s}, row.detail, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, e))
		}
	}

	fr := ui.box_rect(resolved.footer_box)
	P := 6.0 * s
	dl.ui_draw_rect(draw_list, {fr[0] + P, fr[1], max(f32(0), fr[2] - 2.0 * P), 1.0 * s}, ui.color_with_alpha(ui.COLOR_CHROME_BORDER, e))
	if len(props.hints) > 0 {
		key_hints_emit(draw_list, fr[0] + 14.0 * s, fr[1] + 18.0 * s, s, e, props.hints, props.measure)
	}
	for bi in 0..<resolved.button_count {
		b := props.buttons[bi]
		button_emit(draw_list, Button_Props{
			box     = resolved.button_boxes[bi],
			label   = b.label,
			kind    = b.kind,
			scale   = s,
			alpha   = e,
			measure = props.measure,
		})
	}
}
