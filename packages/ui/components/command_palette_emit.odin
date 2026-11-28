package ui_components

import ui ".."
import dl "../draw_list"

command_palette_emit :: proc(draw_list: ^dl.Ui_Draw_List, resolved: Resolved_Command_Palette, props: Command_Palette_Props) {
	if draw_list == nil || !resolved.visible do return
	s := max(f32(1.0), props.scale)
	e := resolved.ease

	modal_frame_emit(draw_list, props.screen_w, props.screen_h, resolved.modal_box, s, e)

	th_body := ui.FONT_CHROME_BODY * s
	for i in 0..<resolved.chip_count {
		chip := props.chips[i]
		r := ui.box_rect(resolved.chip_boxes[i])
		if chip.active {
			dl.ui_draw_rounded_rect(draw_list, r, ui.color_with_alpha(ui.COLOR_CHROME_ACCENT_SOFT, e), 13.0 * s)
		}
		tc := ui.COLOR_CHROME_ACCENT if chip.active else ui.COLOR_CHROME_TEXT_MUTED
		tw := measure_text(props.measure, chip.label, th_body)
		trect := [4]f32{r[0] + 10.0 * s, r[1] + (r[3] - th_body) * 0.5, tw, th_body}
		if chip.active {
			dl.ui_draw_text_bold(draw_list, trect, chip.label, ui.color_with_alpha(tc, e))
		} else {
			dl.ui_draw_text(draw_list, trect, chip.label, ui.color_with_alpha(tc, e))
		}
	}

	sr := ui.box_rect(resolved.search_box)
	text_input_emit(draw_list, Text_Input_Props{
		box               = resolved.search_in_box,
		text              = props.query,
		cursor            = props.cursor,
		sel_start         = props.sel_start,
		sel_end           = props.sel_end,
		has_sel           = props.has_sel,
		placeholder       = props.placeholder,
		font_h            = ui.FONT_CHROME_TITLE * s,
		scale             = s,
		alpha             = e,
		text_color        = ui.COLOR_CHROME_TEXT,
		placeholder_color = ui.COLOR_CHROME_TEXT_FAINT,
		measure           = props.measure,
	})
	dl.ui_draw_rect(draw_list, {sr[0], sr[1] + sr[3], sr[2], 1.0 * s}, ui.color_with_alpha(ui.COLOR_CHROME_BORDER, e))

	if resolved.row_count == 0 {
		lr := ui.box_rect(resolved.list_box)
		tw := measure_text(props.measure, props.empty_text, th_body)
		dl.ui_draw_text(
			draw_list,
			{lr[0] + (lr[2] - tw) * 0.5, lr[1] + (lr[3] - th_body) * 0.5, tw, th_body},
			props.empty_text,
			ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, e),
		)
	} else {
		for k in 0..<resolved.row_count {
			row := props.rows[k]
			rr := resolved.rows[k]
			rrect := ui.box_rect(rr.row_box)
			trect := ui.box_rect(rr.title_box)

			if row.kind != .Header {
				if row.selected {
					dl.ui_draw_rounded_rect(draw_list, rrect, ui.color_with_alpha(ui.COLOR_CHROME_ACCENT_SOFT, e), 8.0 * s)
				} else if row.hovered {
					dl.ui_draw_rounded_rect(draw_list, rrect, ui.color_with_alpha(ui.COLOR_CHROME_HOVER, e), 8.0 * s)
				}
			}

			switch row.kind {
			case .Header:
				dl.ui_draw_text_bold(draw_list, {trect[0], rrect[1] + 10.0 * s, trect[2], ui.FONT_CHROME_META * s}, row.title, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_FAINT, e))
			case .Action:
				if rr.has_right {
					var_caps: [8]string
					cap_n := _palette_split_keycaps(row.shortcut, &var_caps)
					kx := ui.box_rect(rr.right_box)[0]
					for ci in 0..<cap_n {
						kw := keycap_width(props.measure, var_caps[ci], s)
						keycap_emit(draw_list, {kx, rrect[1] + 5.0 * s, kw, 22.0 * s}, var_caps[ci], ui.FONT_CHROME_META * s, s, e, props.measure)
						kx += kw + 3.0 * s
					}
				}
				dl.ui_draw_text(draw_list, {trect[0], rrect[1] + 6.0 * s, trect[2], th_body}, row.title, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, e))
				if len(row.subtitle) > 0 {
					dl.ui_draw_text(draw_list, {trect[0], rrect[1] + 25.0 * s, trect[2], ui.FONT_CHROME_META * s}, row.subtitle, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, e))
				}
			case .Tab:
				if rr.has_badge {
					br := ui.box_rect(rr.badge_box)
					badge_y := rrect[1] + (6.0 * s if len(row.subtitle) > 0 else 8.0 * s)
					keycap_emit(draw_list, {br[0], badge_y, br[2], 22.0 * s}, row.badge_left, ui.FONT_CHROME_META * s, s, e, props.measure)
				}
				if len(row.subtitle) > 0 {
					dl.ui_draw_text(draw_list, {trect[0], rrect[1] + 6.0 * s, trect[2], th_body}, row.title, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, e))
					dl.ui_draw_text(draw_list, {trect[0], rrect[1] + 25.0 * s, trect[2], ui.FONT_CHROME_META * s}, row.subtitle, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, e))
				} else {
					dl.ui_draw_text(draw_list, {trect[0], rrect[1] + (rrect[3] - th_body) * 0.5, trect[2], th_body}, row.title, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, e))
				}
				if rr.has_right {
					rbox := ui.box_rect(rr.right_box)
					rc := row.right_color if row.right_color != {} else ui.COLOR_CHROME_SUCCESS
					ry := rrect[1] + (7.0 * s if len(row.subtitle) > 0 else (rrect[3] - ui.FONT_CHROME_META * s) * 0.5)
					dl.ui_draw_text(draw_list, {rbox[0], ry, rbox[2], ui.FONT_CHROME_META * s}, row.right_text, ui.color_with_alpha(rc, e))
				}
			case .Session:
				dot_col := row.dot_color if row.dot_color != {} else ui.COLOR_CHROME_TEXT_FAINT
				dl.ui_draw_rounded_rect(draw_list, {rrect[0] + 14.0 * s, rrect[1] + 11.0 * s, 7.0 * s, 7.0 * s}, ui.color_with_alpha(dot_col, e), 3.5 * s)
				dl.ui_draw_text(draw_list, {trect[0], rrect[1] + 6.0 * s, trect[2], th_body}, row.title, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, e))
				if len(row.subtitle) > 0 {
					dl.ui_draw_text(draw_list, {trect[0], rrect[1] + 25.0 * s, trect[2], ui.FONT_CHROME_META * s}, row.subtitle, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, e))
				}
				if rr.has_right {
					rbox := ui.box_rect(rr.right_box)
					rc := row.right_color if row.right_color != {} else ui.COLOR_CHROME_TEXT_MUTED
					dl.ui_draw_text(draw_list, {rbox[0], rrect[1] + 7.0 * s, rbox[2], ui.FONT_CHROME_META * s}, row.right_text, ui.color_with_alpha(rc, e))
				}
			}
		}
	}

	if resolved.has_scrollbar {
		dl.ui_draw_rounded_rect(draw_list, ui.box_rect(resolved.scrollbar_box), ui.color_with_alpha(ui.COLOR_CHROME_TEXT_FAINT, e), 1.5 * s)
	}

	fr := ui.box_rect(resolved.footer_box)
	P := 6.0 * s
	dl.ui_draw_rect(draw_list, {fr[0] + P, fr[1], max(f32(0), fr[2] - 2.0 * P), 1.0 * s}, ui.color_with_alpha(ui.COLOR_CHROME_BORDER, e))
	if len(props.hints) > 0 {
		key_hints_emit(draw_list, fr[0] + 14.0 * s, fr[1] + 9.0 * s, s, e, props.hints, props.measure)
	}
}
