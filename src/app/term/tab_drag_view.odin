package term

// Tab Drag Physics & Spatial Mode Transitions
// Part of Tier 3 Application Shell (src/app/term/*).

import ui "../../../packages/ui"

Tab_Rename_State :: struct {
	active:        bool,
	tab_idx:       int,
	input:         Text_Input,
	view_offset_x: f32,
	old_title:     [64]u8,
	old_title_len: int,
}

tab_drag_is_active :: proc(l: ^Layout_State) -> bool {
	if l == nil do return false
	return l.tab_drag.phase != .Idle && l.tab_drag.phase != .Fly_Back
}

tab_drag_is_animating :: proc(l: ^Layout_State) -> bool {
	if l == nil do return false
	if l.tab_drag.drop_animating || l.tab_drag.phase == .Fly_Back do return true
	d := &l.tab_drag
	if d.lift_spring.val != d.lift_spring.target || d.lift_spring.vel != 0.0 do return true
	if d.preview_alpha.val != d.preview_alpha.target || d.preview_alpha.vel != 0.0 do return true
	if d.card_x.val != d.card_x.target || d.card_x.vel != 0.0 do return true
	if d.card_y.val != d.card_y.target || d.card_y.vel != 0.0 do return true
	if d.gap_spring.val != d.gap_spring.target || d.gap_spring.vel != 0.0 do return true
	if d.graft_ratio.val != d.graft_ratio.target || d.graft_ratio.vel != 0.0 do return true
	if d.preview_rect.x.val != d.preview_rect.x.target || d.preview_rect.x.vel != 0.0 do return true
	if d.preview_rect.y.val != d.preview_rect.y.target || d.preview_rect.y.vel != 0.0 do return true
	if d.preview_rect.w.val != d.preview_rect.w.target || d.preview_rect.w.vel != 0.0 do return true
	if d.preview_rect.h.val != d.preview_rect.h.target || d.preview_rect.h.vel != 0.0 do return true
	for i in 0 ..< 64 {
		if d.slot_offsets[i].val != d.slot_offsets[i].target || d.slot_offsets[i].vel != 0.0 do return true
	}
	return false
}

tab_drag_update :: proc(app: ^Term_App, dt: f32) -> bool {
	if app == nil do return false
	d := &app.layout.tab_drag
	animating := false
	omega: f32 = 28.0
	zeta: f32 = 0.86

	if ui.spring_1d_step(&d.lift_spring, dt, omega, zeta) do animating = true
	if ui.spring_1d_step(&d.gap_spring, dt, omega, zeta) do animating = true
	if ui.spring_1d_step(&d.card_x, dt, omega, zeta) do animating = true
	if ui.spring_1d_step(&d.card_y, dt, omega, zeta) do animating = true
	if ui.spring_rect_step(&d.preview_rect, dt, omega, zeta) do animating = true
	if ui.spring_1d_step(&d.preview_alpha, dt, omega, zeta) do animating = true
	if ui.spring_1d_step(&d.graft_ratio, dt, omega, zeta) do animating = true
	for i in 0 ..< 64 {
		if ui.spring_1d_step(&d.slot_offsets[i], dt, omega, zeta) do animating = true
	}

	if d.phase == .Reorder {
		_tab_drag_auto_scroll(app, dt)
	}
	if d.phase == .Fly_Back && !animating {
		d.phase = .Idle
		d.drop_animating = false
	}
	return animating || tab_drag_is_active(&app.layout)
}

@(private = "file")
_tab_drag_auto_scroll :: proc(app: ^Term_App, dt: f32) {
	pill_w := session_pill_width(&app.layout, &app.session_reg)
	g := tab_bar_geometry(&app.layout, pill_w)
	s := app.layout.metrics.scale
	margin := 36.0 * s
	scroll_speed := 300.0 * s
	mx := app.layout.tab_drag.current_mx

	if mx < g.tabs_x + margin {
		app.layout.tab_scroll_offset -= scroll_speed * dt
	} else if mx > g.tabs_end_x - margin {
		app.layout.tab_scroll_offset += scroll_speed * dt
	}
	layout_tab_bar_clamp_scroll(&app.layout, len(app.tabs_mgr.entries), pill_w)
}
