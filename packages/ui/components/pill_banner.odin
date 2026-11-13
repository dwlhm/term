package ui_components

import ui ".."
import dl "../draw_list"

Status_Pill_Props :: struct {
	box:             ui.Ui_Box,
	label:           string,
	attention_count: int,
	busy:            bool,
	active:          bool,
	hovered:         bool,
	scale:           f32,
	alpha:           f32,
	measure:         Text_Measure,
}

status_pill_width :: proc(label: string, scale: f32, measure: Text_Measure) -> f32 {
	if len(label) == 0 do return 0
	s := max(f32(1.0), scale)
	return (10.0 + 6.0 + 6.0 + 11.0) * s + measure_text(measure, label, ui.FONT_CHROME_META * s)
}

@(private = "file")
_status_pill_colors :: proc(props: Status_Pill_Props) -> (bg, dot, text: [4]f32) {
	if props.active {
		bg = ui.COLOR_TAB_ACTIVE_BG
	} else if props.attention_count > 0 {
		bg = ui.COLOR_CHROME_ACCENT_SOFT
	} else {
		bg = ui.COLOR_TAB_HOVER_BG if props.hovered else ui.COLOR_CHROME_SURFACE
	}
	dot = ui.COLOR_CHROME_WARNING if props.attention_count > 0 else (ui.COLOR_CHROME_ACCENT if props.busy else ui.COLOR_CHROME_TEXT_FAINT)
	text = ui.COLOR_CHROME_TEXT if (props.attention_count > 0 || props.active || props.hovered) else ui.COLOR_CHROME_TEXT_MUTED
	return
}

status_pill_emit :: proc(draw_list: ^dl.Ui_Draw_List, props: Status_Pill_Props) {
	if draw_list == nil || len(props.label) == 0 do return
	r := ui.box_rect(props.box)
	if r[2] <= 0 || r[3] <= 0 do return

	s := max(f32(1.0), props.scale)
	e := clamp(props.alpha if props.alpha > 0 else f32(1.0), f32(0.0), f32(1.0))
	bg, dot, text := _status_pill_colors(props)

	dl.ui_draw_rounded_rect(draw_list, r, ui.color_with_alpha(bg, e), ui.RADIUS_MD * s)
	dot_size := 6.0 * s
	dl.ui_draw_rounded_rect(
		draw_list,
		{r[0] + 10.0 * s, r[1] + (r[3] - dot_size) * 0.5, dot_size, dot_size},
		ui.color_with_alpha(dot, e),
		ui.RADIUS_SM * s,
	)
	text_h := ui.FONT_CHROME_META * s
	tw := measure_text(props.measure, props.label, text_h)
	text_rect := [4]f32{r[0] + 22.0 * s, r[1] + (r[3] - text_h) * 0.5, min(tw + 2.0 * s, max(f32(0), r[2] - 26.0 * s)), text_h}
	dl.ui_draw_text(draw_list, text_rect, props.label, ui.color_with_alpha(text, e))
}

Notice_Banner_Props :: struct {
	pane_box:     ui.Ui_Box,
	text:         string,
	dot_color:    [4]f32,
	highlight_bg: bool,
	scale:        f32,
	alpha:        f32,
	measure:      Text_Measure,
}

notice_banner_resolve_emit :: proc(
	scene: ^ui.Ui_Scene,
	draw_list: ^dl.Ui_Draw_List,
	props: Notice_Banner_Props,
) -> (banner_box: ui.Ui_Box, visible: bool) {
	if len(props.text) == 0 do return {}, false
	s := max(f32(1.0), props.scale)
	e := clamp(props.alpha if props.alpha > 0 else f32(1.0), f32(0.0), f32(1.0))
	pr := ui.box_rect(props.pane_box)
	th := ui.FONT_CHROME_META * s
	w := min(measure_text(props.measure, props.text, th) + 34.0 * s, pr[2] - 16.0 * s)
	if w <= 40.0 * s do return {}, false

	banner_box = ui.box_from_rect({pr[0] + pr[2] - w - 8.0 * s, pr[1] + 8.0 * s, w, 24.0 * s})

	if scene != nil {
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
			kind       = .None,
			box        = banner_box,
			parent_box = props.pane_box,
			has_parent = true,
		})
	}

	if draw_list != nil {
		r := ui.box_rect(banner_box)
		bg := ui.COLOR_CHROME_ACCENT_SOFT if props.highlight_bg else ui.COLOR_CHROME_RAISED
		dl.ui_draw_rounded_rect(draw_list, r, ui.color_with_alpha(bg, e), ui.RADIUS_MD * s)
		dl.ui_draw_rounded_rect(draw_list, {r[0] + 10.0 * s, r[1] + 9.0 * s, 6.0 * s, 6.0 * s}, ui.color_with_alpha(props.dot_color, e), ui.RADIUS_SM * s)
		dl.ui_draw_text(
			draw_list,
			{r[0] + 22.0 * s, r[1] + (r[3] - th) * 0.5, max(f32(0), w - 30.0 * s), th},
			props.text,
			ui.color_with_alpha(ui.COLOR_CHROME_TEXT, e),
		)
	}
	return banner_box, true
}

Floating_Surface_Chrome_Kind :: enum u8 {
	None,
	Card,
	Modal,
}

Floating_Surface_Chrome_Props :: struct {
	pane_box: ui.Ui_Box,
	kind:     Floating_Surface_Chrome_Kind,
	title:    string,
	id:       u32,
	scale:    f32,
	alpha:    f32,
	screen_w: f32,
	screen_h: f32,
}

floating_surface_chrome_resolve :: proc(
	scene: ^ui.Ui_Scene,
	props: Floating_Surface_Chrome_Props,
) -> (chrome_box, header_box: ui.Ui_Box, visible: bool) {
	if props.kind == .None do return {}, {}, false
	s := max(f32(1.0), props.scale)
	pr := ui.box_rect(props.pane_box)
	hdr_h := (32.0 * s) if len(props.title) > 0 else f32(0.0)
	chrome_box = ui.box_from_rect({pr[0], pr[1] - hdr_h, pr[2], pr[3] + hdr_h})

	work := chrome_box
	if hdr_h > 0 {
		header_box = ui.box_cut_top(&work, hdr_h)
	}

	if scene != nil {
		if props.kind == .Modal {
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
				kind        = .Modal_Backdrop,
				id          = props.id,
				box         = ui.box_root(props.screen_w, props.screen_h),
				cursor      = .Default,
				is_backdrop = true,
			})
		}
		if hdr_h > 0 {
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
				kind   = .Floating_Surface_Header,
				id     = props.id,
				box    = header_box,
				cursor = .Pointer,
			})
			ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
				kind       = .Floating_Surface_Header,
				id         = props.id,
				box        = header_box,
				parent_box = chrome_box,
				has_parent = true,
			})
		}
	}
	return chrome_box, header_box, true
}

floating_surface_chrome_emit :: proc(
	draw_list: ^dl.Ui_Draw_List,
	props: Floating_Surface_Chrome_Props,
	chrome_box, header_box: ui.Ui_Box,
) {
	if draw_list == nil || props.kind == .None do return
	s := max(f32(1.0), props.scale)
	e := clamp(props.alpha if props.alpha > 0 else f32(1.0), f32(0.0), f32(1.0))
	mr := ui.box_rect(chrome_box)

	if props.kind == .Modal {
		dl.ui_draw_rect(draw_list, {0, 0, props.screen_w, props.screen_h}, ui.color_with_alpha(ui.COLOR_CHROME_BACKDROP, e))
		dl.ui_draw_shadow(draw_list, {mr[0], mr[1] + 6.0 * s, mr[2], mr[3]}, ui.color_with_alpha(ui.COLOR_CHROME_SHADOW, e), ui.RADIUS_LG * s)
		dl.ui_draw_rounded_rect(draw_list, mr, ui.color_with_alpha(ui.COLOR_CHROME_SURFACE, e), ui.RADIUS_LG * s)
	} else {
		rad := ui.RADIUS_LG * s
		dl.ui_draw_shadow(draw_list, {mr[0], mr[1] + 5.0 * s, mr[2], mr[3]}, ui.color_with_alpha(ui.COLOR_CHROME_SHADOW, e), rad)
		dl.ui_draw_rounded_rect(draw_list, mr, ui.color_with_alpha(ui.COLOR_CHROME_SURFACE, e), rad)
	}

	hr := ui.box_rect(header_box)
	if hr[3] > 0 && len(props.title) > 0 {
		txt_h := ui.FONT_CHROME_BODY * s
		tbox := ui.box_center_y(ui.box_inset(header_box, 14.0 * s, 0), txt_h)
		dl.ui_draw_text_bold(draw_list, ui.box_rect(tbox), props.title, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, e))
	}
}
