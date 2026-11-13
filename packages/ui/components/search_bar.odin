package ui_components

import ui ".."
import dl "../draw_list"

Search_Bar_Props :: struct {
	active:      bool,
	screen_w:    f32,
	top_y:       f32,
	scale:       f32,
	query:       string,
	cursor:      int,
	sel_start:   int,
	sel_end:     int,
	has_sel:     bool,
	has_match:   bool,
	placeholder: string,
	measure:     Text_Measure,
}

Resolved_Search_Bar :: struct {
	bar_box:      ui.Ui_Box,
	input_box:    ui.Ui_Box,
	status_box:   ui.Ui_Box,
	status_text:  string,
	status_color: [4]f32,
	visible:      bool,
}

search_bar_resolve :: proc(scene: ^ui.Ui_Scene, props: Search_Bar_Props) -> Resolved_Search_Bar {
	if !props.active do return {}
	s := max(f32(1.0), props.scale)
	bar_w := min(360.0 * s, max(f32(0), props.screen_w - 40.0 * s))
	bar_h := 34.0 * s
	if bar_w <= 40.0 * s do return {}

	x := max(f32(0), props.screen_w - bar_w - 20.0 * s)
	y := props.top_y + 10.0 * s
	bar_box := ui.box_from_rect({x, y, bar_w, bar_h})

	has_query := len(props.query) > 0
	status := "0/0" if !has_query else ("1/1" if props.has_match else "0/0")
	status_h := ui.FONT_CHROME_META * s
	status_w := measure_text(props.measure, status, status_h)
	status_color := ui.COLOR_CHROME_SUCCESS if (props.has_match && has_query) else ui.COLOR_CHROME_TEXT_MUTED

	inner := ui.box_inset(bar_box, 14.0 * s, 0)
	status_slot := ui.box_cut_right(&inner, status_w + 2.0 * s, 8.0 * s)
	status_box := ui.box_center_y(status_slot, status_h)
	input_box := ui.box_center_y(inner, ui.FONT_CHROME_BODY * s)

	if scene != nil {
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
			kind   = .Search_Input,
			box    = bar_box,
			cursor = .Text,
		})
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
			kind = .Search_Input,
			box  = bar_box,
		})
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
			kind       = .Search_Input,
			index      = 1,
			box        = input_box,
			parent_box = bar_box,
			has_parent = true,
		})
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
			kind       = .Search_Input,
			index      = 2,
			box        = status_box,
			parent_box = bar_box,
			has_parent = true,
		})
	}

	return Resolved_Search_Bar{
		bar_box      = bar_box,
		input_box    = input_box,
		status_box   = status_box,
		status_text  = status,
		status_color = status_color,
		visible      = true,
	}
}

search_bar_emit :: proc(draw_list: ^dl.Ui_Draw_List, resolved: Resolved_Search_Bar, props: Search_Bar_Props) {
	if draw_list == nil || !resolved.visible do return
	s := max(f32(1.0), props.scale)
	r := ui.box_rect(resolved.bar_box)
	radius := ui.RADIUS_MD * s

	dl.ui_draw_shadow(draw_list, {r[0], r[1] + 2.0 * s, r[2], r[3]}, ui.COLOR_CHROME_SHADOW, radius, {}, 4.0 * s)
	dl.ui_draw_rounded_rect(draw_list, r, ui.COLOR_CHROME_RAISED, radius)

	placeholder := props.placeholder if len(props.placeholder) > 0 else "Find in scrollback…"
	text_input_emit(draw_list, Text_Input_Props{
		box               = resolved.input_box,
		text              = props.query,
		cursor            = props.cursor,
		sel_start         = props.sel_start,
		sel_end           = props.sel_end,
		has_sel           = props.has_sel,
		placeholder       = placeholder,
		font_h            = ui.FONT_CHROME_BODY * s,
		scale             = s,
		alpha             = 1.0,
		text_color        = ui.COLOR_CHROME_TEXT,
		placeholder_color = ui.COLOR_CHROME_TEXT_FAINT,
		measure           = props.measure,
	})

	dl.ui_draw_text(draw_list, ui.box_rect(resolved.status_box), resolved.status_text, resolved.status_color)
}
