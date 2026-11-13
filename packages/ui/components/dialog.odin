package ui_components

import ui ".."
import dl "../draw_list"

MAX_LIST_DIALOG_ROWS :: 16
MAX_LIST_DIALOG_BUTTONS :: 4

modal_ease :: proc "contextless" (t: f32) -> f32 {
	return 1.0 - (1.0 - t) * (1.0 - t) * (1.0 - t)
}

Modal_Anim :: struct {
	visible: bool,
	closing: bool,
	t:       f32,
}

modal_anim_open :: proc "contextless" (a: ^Modal_Anim) {
	if a == nil do return
	a^ = {visible = true}
}

modal_anim_close :: proc "contextless" (a: ^Modal_Anim) {
	if a == nil || !a.visible do return
	a.visible = false
	a.closing = true
}

modal_anim_update :: proc "contextless" (a: ^Modal_Anim, dt: f32) -> (animating: bool) {
	if a == nil do return false
	if a.visible {
		a.t = min(f32(1.0), a.t + dt / 0.12)
	} else if a.closing {
		a.t = max(f32(0.0), a.t - dt / 0.09)
		a.closing = a.t > 0
	}
	return (a.t > 0 && a.t < 1) || a.closing
}

modal_anim_shown :: proc "contextless" (a: Modal_Anim) -> bool {
	return a.visible || a.closing
}

modal_frame_emit :: proc(
	draw_list: ^dl.Ui_Draw_List,
	screen_w, screen_h: f32,
	modal_box: ui.Ui_Box,
	scale, ease: f32,
) {
	if draw_list == nil do return
	s := max(f32(1.0), scale)
	e := clamp(ease, f32(0.0), f32(1.0))
	r := ui.box_rect(modal_box)
	dl.ui_draw_rect(draw_list, {0, 0, screen_w, screen_h}, ui.color_with_alpha(ui.COLOR_CHROME_BACKDROP, e))
	dl.ui_draw_shadow(draw_list, {r[0], r[1] + 6.0 * s, r[2], r[3]}, ui.color_with_alpha(ui.COLOR_CHROME_SHADOW, e), ui.RADIUS_LG * s)
	dl.ui_draw_rounded_rect(draw_list, r, ui.color_with_alpha(ui.COLOR_CHROME_SURFACE, e), ui.RADIUS_LG * s)
}

Confirm_Dialog_Props :: struct {
	screen_w:       f32,
	screen_h:       f32,
	scale:          f32,
	anim:           Modal_Anim,
	title:          string,
	highlight_text: string,
	body_text:      string,
	cancel_label:   string,
	confirm_label:  string,
	confirm_kind:   Button_Kind,
	hints:          [][2]string,
	measure:        Text_Measure,
}

Resolved_Confirm_Dialog :: struct {
	visible:     bool,
	ease:        f32,
	modal_box:   ui.Ui_Box,
	body_box:    ui.Ui_Box,
	footer_box:  ui.Ui_Box,
	cancel_box:  ui.Ui_Box,
	confirm_box: ui.Ui_Box,
}

confirm_dialog_resolve :: proc(scene: ^ui.Ui_Scene, props: Confirm_Dialog_Props) -> Resolved_Confirm_Dialog {
	if !modal_anim_shown(props.anim) do return {}
	s := max(f32(1.0), props.scale)
	e := modal_ease(props.anim.t)
	mw := min(520.0 * s, max(f32(120.0), props.screen_w - 32.0 * s))
	mh := 132.0 * s
	mx := (props.screen_w - mw) * 0.5
	my := max(72.0 * s, props.screen_h * 0.2) + (1.0 - e) * 8.0 * s

	modal_box := ui.box_from_rect({mx, my, mw, mh})
	work := modal_box
	footer_box := ui.box_cut_bottom(&work, 52.0 * s)
	body_box := work

	footer_inner := ui.box_inset(footer_box, 6.0 * s, 10.0 * s)
	confirm_w := button_width(props.measure, props.confirm_label, s)
	cancel_w := button_width(props.measure, props.cancel_label, s)
	confirm_box := ui.box_cut_right(&footer_inner, confirm_w, 8.0 * s)
	cancel_box := ui.box_cut_right(&footer_inner, cancel_w, 8.0 * s)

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
		button_resolve(scene, Button_Props{
			box         = cancel_box,
			parent_box  = modal_box,
			has_parent  = true,
			label       = props.cancel_label,
			kind        = .Normal,
			scale       = s,
			alpha       = e,
			measure     = props.measure,
			target_kind = .Modal_Button,
			index       = 0,
		})
		button_resolve(scene, Button_Props{
			box         = confirm_box,
			parent_box  = modal_box,
			has_parent  = true,
			label       = props.confirm_label,
			kind        = props.confirm_kind,
			scale       = s,
			alpha       = e,
			measure     = props.measure,
			target_kind = .Modal_Button,
			index       = 1,
		})
	}

	return Resolved_Confirm_Dialog{
		visible     = true,
		ease        = e,
		modal_box   = modal_box,
		body_box    = body_box,
		footer_box  = footer_box,
		cancel_box  = cancel_box,
		confirm_box = confirm_box,
	}
}

confirm_dialog_emit :: proc(draw_list: ^dl.Ui_Draw_List, resolved: Resolved_Confirm_Dialog, props: Confirm_Dialog_Props) {
	if draw_list == nil || !resolved.visible do return
	s := max(f32(1.0), props.scale)
	e := resolved.ease

	modal_frame_emit(draw_list, props.screen_w, props.screen_h, resolved.modal_box, s, e)

	mr := ui.box_rect(resolved.modal_box)
	x := mr[0] + 20.0 * s
	w := max(f32(0), mr[2] - 40.0 * s)
	dl.ui_draw_text_bold(draw_list, {x, mr[1] + 16.0 * s, w, ui.FONT_CHROME_TITLE * s}, props.title, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, e))
	if len(props.highlight_text) > 0 {
		dl.ui_draw_text(draw_list, {x, mr[1] + 42.0 * s, w, ui.FONT_CHROME_BODY * s}, props.highlight_text, ui.color_with_alpha(ui.COLOR_CHROME_ACCENT, e))
	}
	if len(props.body_text) > 0 {
		dl.ui_draw_text(draw_list, {x, mr[1] + 62.0 * s, w, ui.FONT_CHROME_META * s}, props.body_text, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, e))
	}

	fr := ui.box_rect(resolved.footer_box)
	dl.ui_draw_rect(draw_list, {fr[0] + 6.0 * s, fr[1], max(f32(0), fr[2] - 12.0 * s), 1.0 * s}, ui.color_with_alpha(ui.COLOR_CHROME_BORDER, e))
	if len(props.hints) > 0 {
		key_hints_emit(draw_list, fr[0] + 14.0 * s, fr[1] + 16.0 * s, s, e, props.hints, props.measure)
	}

	button_emit(draw_list, Button_Props{
		box     = resolved.cancel_box,
		label   = props.cancel_label,
		kind    = .Normal,
		scale   = s,
		alpha   = e,
		measure = props.measure,
	})
	button_emit(draw_list, Button_Props{
		box     = resolved.confirm_box,
		label   = props.confirm_label,
		kind    = props.confirm_kind,
		scale   = s,
		alpha   = e,
		measure = props.measure,
	})
}
