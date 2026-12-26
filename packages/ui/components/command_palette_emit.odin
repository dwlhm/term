package ui_components

import ui ".."
import dl "../draw_list"

command_palette_emit :: proc(draw_list: ^dl.Ui_Draw_List, resolved: Resolved_Command_Palette, props: Command_Palette_Props) {
	if draw_list == nil || !resolved.visible do return
	s := max(f32(1.0), props.scale)
	e := resolved.ease

	modal_frame_emit(draw_list, props.screen_w, props.screen_h, resolved.modal_box, s, e)

	th_body := ui.FONT_CHROME_BODY * s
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
