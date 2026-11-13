package ui_components

import ui ".."
import dl "../draw_list"

SCROLLBAR_WIDTH     :: f32(5.0)
SCROLLBAR_MARGIN    :: f32(4.0)
SCROLLBAR_MIN_THUMB :: f32(20.0)
SCROLLBAR_HIT_SLOP  :: f32(6.0)

Scrollbar_Props :: struct {
	pane_id:       u32,
	pane_index:    int,
	pane_rect:     [4]f32,
	rows_visible:  int,
	history:       int,
	scroll_offset: int,
	scale:         f32,
	hovered:       bool,
	dragging:      bool,
}

Scrollbar_Geometry :: struct {
	track_box: ui.Ui_Box,
	thumb_box: ui.Ui_Box,
	hit_box:   ui.Ui_Box,
	track_x:   f32,
	track_y:   f32,
	track_h:   f32,
	thumb_y:   f32,
	thumb_h:   f32,
	valid:     bool,
}

scrollbar_geometry :: proc(
	pane_rect: [4]f32,
	rows_visible, history, scroll_offset: int,
	scale: f32 = 1.0,
) -> Scrollbar_Geometry {
	if history <= 0 || rows_visible <= 0 do return {}

	s := max(f32(1.0), scale)
	track_h := max(f32(1.0), pane_rect[3] - 16.0 * s)
	visible := f32(rows_visible)
	total := visible + f32(history)
	thumb_h := max(SCROLLBAR_MIN_THUMB * s, track_h * (visible / total))
	progress := f32(scroll_offset) / f32(history)
	thumb_y := pane_rect[1] + 8.0 * s + (track_h - thumb_h) * (1.0 - clamp(progress, f32(0.0), f32(1.0)))
	track_x := pane_rect[0] + pane_rect[2] - (SCROLLBAR_WIDTH + SCROLLBAR_MARGIN) * s
	track_y := pane_rect[1] + 8.0 * s
	track_w := SCROLLBAR_WIDTH * s
	slop := SCROLLBAR_HIT_SLOP * s

	return Scrollbar_Geometry{
		track_box = ui.box_from_rect({track_x, track_y, track_w, track_h}),
		thumb_box = ui.box_from_rect({track_x, thumb_y, track_w, thumb_h}),
		hit_box   = ui.box_from_rect({max(f32(0), track_x - slop), track_y, track_w + 2.0 * slop, track_h}),
		track_x   = track_x,
		track_y   = track_y,
		track_h   = track_h,
		thumb_y   = thumb_y,
		thumb_h   = thumb_h,
		valid     = true,
	}
}

scrollbar_resolve :: proc(scene: ^ui.Ui_Scene, props: Scrollbar_Props) -> Scrollbar_Geometry {
	geom := scrollbar_geometry(props.pane_rect, props.rows_visible, props.history, props.scroll_offset, props.scale)
	if !geom.valid do return geom

	if scene != nil {
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
			kind   = .Pane_Scrollbar,
			index  = props.pane_index,
			id     = props.pane_id,
			box    = geom.hit_box,
			cursor = .Pointer,
		})
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
			kind  = .Pane_Scrollbar,
			index = props.pane_index,
			id    = props.pane_id,
			box   = geom.track_box,
		})
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
			kind       = .Pane_Scrollbar,
			index      = props.pane_index,
			id         = props.pane_id,
			box        = geom.thumb_box,
			parent_box = geom.track_box,
			has_parent = true,
		})
	}
	return geom
}

scrollbar_emit :: proc(draw_list: ^dl.Ui_Draw_List, geom: Scrollbar_Geometry, props: Scrollbar_Props) {
	if draw_list == nil || !geom.valid do return
	s := max(f32(1.0), props.scale)
	alpha: f32 = 0.70 if props.dragging else (0.55 if props.hovered else 0.30)
	col := ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, alpha)
	dl.ui_draw_rounded_rect(draw_list, ui.box_rect(geom.thumb_box), col, SCROLLBAR_WIDTH * 0.5 * s)
}

scrollbar_track_travel :: proc(geom: Scrollbar_Geometry) -> f32 {
	return max(f32(0.0), geom.track_h - geom.thumb_h)
}

scrollbar_offset_from_pointer :: proc(geom: Scrollbar_Geometry, my, grab_offset: f32, history: int) -> int {
	if history <= 0 || !geom.valid do return 0
	travel := scrollbar_track_travel(geom)
	if travel <= 0.0 do return 0
	thumb_top := clamp(my - grab_offset, geom.track_y, geom.track_y + travel)
	progress := 1.0 - (thumb_top - geom.track_y) / travel
	return int(clamp(progress, f32(0.0), f32(1.0)) * f32(history) + 0.5)
}
