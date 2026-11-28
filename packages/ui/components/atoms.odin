package ui_components

import ui ".."
import dl "../draw_list"

Text_Measure :: struct {
	ctx:   rawptr,
	width: ui.Text_Measure_Proc,
}

measure_text :: proc(m: Text_Measure, text: string, height: f32) -> f32 {
	if len(text) == 0 do return 0
	if m.width != nil {
		return m.width(m.ctx, text, height)
	}
	return f32(len(text)) * height * 0.52
}

Button_Kind :: enum u8 {
	Normal,
	Primary,
	Danger,
}

Button_Props :: struct {
	box:         ui.Ui_Box,
	parent_box:  ui.Ui_Box,
	has_parent:  bool,
	label:       string,
	kind:        Button_Kind,
	scale:       f32,
	alpha:       f32,
	measure:     Text_Measure,
	target_kind: ui.Ui_Target_Kind,
	index:       int,
	id:          u32,
}

button_width :: proc(measure: Text_Measure, label: string, scale: f32) -> f32 {
	s := max(f32(1.0), scale)
	return measure_text(measure, label, ui.FONT_CHROME_BODY * s) + 24.0 * s
}

button_resolve :: proc(scene: ^ui.Ui_Scene, props: Button_Props) {
	if scene == nil do return
	kind := props.target_kind if props.target_kind != .None else .Modal_Button
	ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
		kind   = kind,
		index  = props.index,
		id     = props.id,
		box    = props.box,
		cursor = .Pointer,
	})
	ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
		kind       = kind,
		index      = props.index,
		id         = props.id,
		box        = props.box,
		parent_box = props.parent_box,
		has_parent = props.has_parent,
	})
}

button_emit :: proc(draw_list: ^dl.Ui_Draw_List, props: Button_Props) {
	if draw_list == nil do return
	s := max(f32(1.0), props.scale)
	e := clamp(props.alpha, f32(0.0), f32(1.0))
	if e <= 0.001 do return

	r := ui.box_rect(props.box)
	th := ui.FONT_CHROME_BODY * s
	bg := ui.COLOR_CHROME_ACCENT_SOFT if props.kind == .Primary else ui.COLOR_CHROME_RAISED
	dl.ui_draw_rounded_rect(draw_list, r, ui.color_with_alpha(bg, e), ui.RADIUS_MD * s)

	tc := ui.COLOR_CHROME_ACCENT if props.kind == .Primary else (ui.COLOR_CHROME_DANGER if props.kind == .Danger else ui.COLOR_CHROME_TEXT)
	tbox := ui.box_center_y(ui.box_inset(props.box, 12.0 * s, 0), th)
	trect := ui.box_rect(tbox)
	if props.kind == .Primary {
		dl.ui_draw_text_bold(draw_list, trect, props.label, ui.color_with_alpha(tc, e))
	} else {
		dl.ui_draw_text(draw_list, trect, props.label, ui.color_with_alpha(tc, e))
	}
}

button_resolve_and_emit :: proc(scene: ^ui.Ui_Scene, draw_list: ^dl.Ui_Draw_List, props: Button_Props) {
	button_resolve(scene, props)
	button_emit(draw_list, props)
}

keycap_width :: proc(measure: Text_Measure, label: string, scale: f32) -> f32 {
	s := max(f32(1.0), scale)
	return max(22.0 * s, measure_text(measure, label, ui.FONT_CHROME_META * s) + 12.0 * s)
}

keycap_emit :: proc(
	draw_list: ^dl.Ui_Draw_List,
	rect: [4]f32,
	label: string,
	lh, scale, alpha: f32,
	measure: Text_Measure,
) {
	if draw_list == nil do return
	s := max(f32(1.0), scale)
	e := clamp(alpha, f32(0.0), f32(1.0))
	tw := measure_text(measure, label, lh)
	dl.ui_draw_rounded_rect(draw_list, rect, ui.color_with_alpha(ui.COLOR_CHROME_KEYCAP_BG, e), ui.RADIUS_SM * s)
	trect := [4]f32{rect[0] + (rect[2] - tw) * 0.5, rect[1] + (rect[3] - lh) * 0.5, tw, lh}
	dl.ui_draw_text(draw_list, trect, label, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, e))
}

key_hints_emit :: proc(
	draw_list: ^dl.Ui_Draw_List,
	x, y, scale, alpha: f32,
	hints: [][2]string,
	measure: Text_Measure,
) -> f32 {
	s := max(f32(1.0), scale)
	e := clamp(alpha, f32(0.0), f32(1.0))
	fx := x
	th := ui.FONT_CHROME_META * s
	for h in hints {
		kw := keycap_width(measure, h[0], s)
		lw := measure_text(measure, h[1], th)
		keycap_emit(draw_list, {fx, y, kw, 20.0 * s}, h[0], th, s, e, measure)
		if draw_list != nil {
			dl.ui_draw_text(
				draw_list,
				{fx + kw + 5.0 * s, y + (20.0 * s - th) * 0.5, lw, th},
				h[1],
				ui.color_with_alpha(ui.COLOR_CHROME_TEXT_FAINT, e),
			)
		}
		fx += kw + 5.0 * s + lw + 14.0 * s
	}
	return fx
}

Text_Input_Props :: struct {
	box:               ui.Ui_Box,
	text:              string,
	cursor:            int,
	sel_start:         int,
	sel_end:           int,
	has_sel:           bool,
	placeholder:       string,
	font_h:            f32,
	scale:             f32,
	alpha:             f32,
	text_color:        [4]f32,
	placeholder_color: [4]f32,
	clip_rect:         [4]f32,
	measure:           Text_Measure,
}

Text_Input_Layout :: struct {
	has_caret:  bool,
	caret_rect: [4]f32,
	has_sel:    bool,
	sel_rect:   [4]f32,
	has_text:   bool,
	text_rect:  [4]f32,
}

text_input_layout :: proc(props: Text_Input_Props) -> Text_Input_Layout {
	s := max(f32(1.0), props.scale)
	r := ui.box_rect(props.box)
	if r[2] <= 0 || r[3] <= 0 do return {}

	th := props.font_h if props.font_h > 0 else ui.FONT_CHROME_BODY * s
	ty := r[1] + (r[3] - th) * 0.5
	right_limit := r[0] + r[2]
	has_text := len(props.text) > 0
	caret_w := 2.0 * s
	out: Text_Input_Layout

	if props.has_sel && has_text {
		s_idx := clamp(props.sel_start, 0, len(props.text))
		e_idx := clamp(props.sel_end, 0, len(props.text))
		if s_idx < e_idx {
			sel_x := r[0] + measure_text(props.measure, props.text[:s_idx], th)
			sel_w := min(measure_text(props.measure, props.text[s_idx:e_idx], th), max(f32(0), right_limit - sel_x))
			if sel_w > 0 {
				out.has_sel = true
				out.sel_rect = {sel_x, ty, sel_w, th}
			}
		}
	} else {
		cur_prefix := props.text[:clamp(props.cursor, 0, len(props.text))] if has_text else ""
		cur_x := r[0] + measure_text(props.measure, cur_prefix, th)
		if cur_x <= right_limit {
			out.has_caret = true
			out.caret_rect = {cur_x, ty + 1.0 * s, caret_w, max(f32(1.0), th - 2.0 * s)}
		}
	}

	txt := props.text if has_text else props.placeholder
	if len(txt) > 0 {
		offset_x := f32(0.0) if has_text else (caret_w + 3.0 * s)
		text_w := max(f32(0.0), r[2] - offset_x)
		if text_w > 0 {
			out.has_text = true
			out.text_rect = {r[0] + offset_x, ty, text_w, th}
		}
	}
	return out
}

text_input_emit :: proc(draw_list: ^dl.Ui_Draw_List, props: Text_Input_Props) {
	if draw_list == nil do return
	s := max(f32(1.0), props.scale)
	e := clamp(props.alpha if props.alpha > 0 else f32(1.0), f32(0.0), f32(1.0))
	layout := text_input_layout(props)
	has_text := len(props.text) > 0

	if layout.has_sel {
		dl.ui_draw_rounded_rect(draw_list, layout.sel_rect, ui.color_with_alpha(ui.COLOR_CHROME_ACCENT_SOFT, e), ui.RADIUS_SM * s, props.clip_rect)
	}
	if layout.has_caret {
		dl.ui_draw_rect(draw_list, layout.caret_rect, ui.color_with_alpha(ui.COLOR_CHROME_ACCENT, e), props.clip_rect)
	}
	if layout.has_text {
		txt := props.text if has_text else props.placeholder
		col := props.text_color if has_text else props.placeholder_color
		if col == {} {
			col = ui.COLOR_CHROME_TEXT if has_text else ui.COLOR_CHROME_TEXT_FAINT
		}
		dl.ui_draw_text(draw_list, layout.text_rect, txt, ui.color_with_alpha(col, e), props.clip_rect)
	}
}
