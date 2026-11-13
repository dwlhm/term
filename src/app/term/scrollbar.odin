package term

// Scrollback scrollbar geometry and drag interaction.
// Re-exports geometry/offset calculations from packages/ui/components.

import comp "../../../packages/ui/components"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

SCROLLBAR_WIDTH     :: comp.SCROLLBAR_WIDTH
SCROLLBAR_MARGIN    :: comp.SCROLLBAR_MARGIN
SCROLLBAR_MIN_THUMB :: comp.SCROLLBAR_MIN_THUMB
SCROLLBAR_HIT_SLOP  :: comp.SCROLLBAR_HIT_SLOP

Scrollbar_Geometry :: comp.Scrollbar_Geometry
scrollbar_geometry :: comp.scrollbar_geometry
scrollbar_offset_from_pointer :: comp.scrollbar_offset_from_pointer
track_travel :: comp.scrollbar_track_travel

scrollbar_props_for_pane :: proc(
	pane: ^mux_feat.Pane_Entry,
	pane_idx: int,
	scale: f32 = 1.0,
	hovered: bool = false,
	dragging: bool = false,
) -> (props: comp.Scrollbar_Props, ok: bool) {
	if pane == nil || pane.session == nil do return {}, false
	g, _, _ := sess_feat.session_pane_parts(pane.session, pane.surface_id)
	scroll_off := sess_feat.session_pane_scroll_offset(pane.session, pane.surface_id)
	if g == nil || scroll_off == nil || g.history_count <= 0 || g.row_count <= 0 do return {}, false
	return comp.Scrollbar_Props{
		pane_id       = pane.id,
		pane_index    = pane_idx,
		pane_rect     = pane.rect,
		rows_visible  = g.row_count,
		history       = g.history_count,
		scroll_offset = scroll_off^,
		scale         = scale,
		hovered       = hovered,
		dragging      = dragging,
	}, true
}

scrollbar_geometry_for_pane :: proc(pane: ^mux_feat.Pane_Entry, scale: f32 = 1.0) -> Scrollbar_Geometry {
	if pane == nil || pane.session == nil do return {}
	g, _, _ := sess_feat.session_pane_parts(pane.session, pane.surface_id)
	scroll_off := sess_feat.session_pane_scroll_offset(pane.session, pane.surface_id)
	if g == nil || scroll_off == nil do return {}
	return scrollbar_geometry(
		pane.rect,
		g.row_count,
		g.history_count,
		scroll_off^,
		scale,
	)
}

// scrollbar_hit_pane returns the pane whose scrollbar track contains the point.
scrollbar_hit_pane :: proc(app: ^Term_App, mx, my: f32) -> ^mux_feat.Pane_Entry {
	if app == nil do return nil
	s := max(1.0, app.layout.metrics.scale)
	slop := SCROLLBAR_HIT_SLOP * s
	for &pane in app.mux.panes {
		geometry := scrollbar_geometry_for_pane(&pane, s)
		if !geometry.valid do continue
		if mx < geometry.track_x - slop || mx > geometry.track_x + SCROLLBAR_WIDTH * s + slop do continue
		if my < geometry.track_y || my > geometry.track_y + geometry.track_h do continue
		return &pane
	}
	return nil
}

// scrollbar_begin_drag starts dragging the thumb, jumping it under the pointer.
scrollbar_begin_drag :: proc(app: ^Term_App, pane: ^mux_feat.Pane_Entry, my: f32) -> bool {
	if app == nil || pane == nil do return false
	geometry := scrollbar_geometry_for_pane(pane, max(1.0, app.layout.metrics.scale))
	if !geometry.valid do return false

	inside_thumb := my >= geometry.thumb_y && my <= geometry.thumb_y + geometry.thumb_h
	app.mouse.scrollbar_pane_id = pane.id
	app.mouse.scrollbar_drag_offset = (my - geometry.thumb_y) if inside_thumb else geometry.thumb_h * 0.5
	if !inside_thumb do scrollbar_update_drag(app, pane, my)
	return true
}

// scrollbar_update_drag maps the pointer position onto the scroll offset.
scrollbar_update_drag :: proc(app: ^Term_App, pane: ^mux_feat.Pane_Entry, my: f32) {
	if app == nil || pane == nil || pane.session == nil do return
	g, _, _ := sess_feat.session_pane_parts(pane.session, pane.surface_id)
	scroll_off := sess_feat.session_pane_scroll_offset(pane.session, pane.surface_id)
	if g == nil || scroll_off == nil || g.history_count <= 0 do return

	geometry := scrollbar_geometry_for_pane(pane, max(1.0, app.layout.metrics.scale))
	scroll_off^ = scrollbar_offset_from_pointer(
		geometry,
		my,
		app.mouse.scrollbar_drag_offset,
		g.history_count,
	)
}

scrollbar_drag_active :: proc(app: ^Term_App) -> bool {
	return app != nil && app.mouse.scrollbar_pane_id != 0
}

scrollbar_end_drag :: proc(app: ^Term_App) {
	if app != nil do app.mouse.scrollbar_pane_id = 0
}
