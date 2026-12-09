package term

// Uniform Window Margin, Pane Gap, & Floating Pane Geometry Engine
// Part of Tier 3 Application Shell (src/app/term/*).
// Invariant: Window Outer Margin == Inner Pane Gap == WINDOW_MARGIN.

import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import splits "../../../packages/ui/splits"

Tab_Drag_State :: struct {
	phase:             comp.Tab_Drag_Phase,
	tab_idx:           int,
	start_mx:          f32,
	start_my:          f32,
	current_mx:        f32,
	current_my:        f32,
	offset_x:          f32,
	drop_animating:    bool,
	drop_offset_x:     f32,
	drop_tab_idx:      int,
	grab_offset_x:     f32,
	origin_active_idx: int,
	target_pane_id:    u32,
	target_canvas_idx: int,
	drop_zone:         splits.Split_Drop_Zone,
	lift_spring:       ui.Spring_1D,
	gap_spring:        ui.Spring_1D,
	card_x:            ui.Spring_1D,
	card_y:            ui.Spring_1D,
	preview_rect:      ui.Spring_Rect,
	preview_alpha:     ui.Spring_1D,
	slot_offsets:      [64]ui.Spring_1D,
	graft_node:        ^splits.Split_Node,
	graft_ratio:       ui.Spring_1D,
}

Layout_State :: struct {
	screen_w:             f32,
	screen_h:             f32,
	mouse_y:              f32,
	is_fullscreen:        bool,
	tab_bar_hovered:      bool,
	tab_bar_hover:        Tab_Bar_Hover,
	tab_bar_force:        bool,
	tab_bar_reveal_timer: f32, // Seconds to keep tab bar visible after an action in fullscreen
	tab_bar_anim_t:       f32, // 0.0 (hidden) .. 1.0 (fully visible)
	tab_scroll_offset:    f32, // Horizontal scroll offset for tab bar
	tab_leads:            [comp.MAX_RESOLVED_TABS]f32, // Group tray/badge offset before each tab (set by tab_bar_view_props)
	tab_trailing_pad:     f32, // Trailing tray right pad when the last tab is grouped (set by tab_bar_view_props)
	tab_drag:             Tab_Drag_State,
	tab_rename:           Tab_Rename_State,
	cmd_held:             bool,
	metrics:              Visual_Metrics,
}

layout_init :: proc(l: ^Layout_State, scale: f32 = 1.0, pad_x: f32 = DEFAULT_PANE_PAD_X, pad_y: f32 = DEFAULT_PANE_PAD_Y, pane_opacity: f32 = 0.45) {
	if l == nil do return
	l.metrics = visual_metrics_make(scale, pad_x, pad_y, pane_opacity)
	l.screen_w = f32(DEFAULT_WINDOW_WIDTH) * l.metrics.scale
	l.screen_h = f32(DEFAULT_WINDOW_HEIGHT) * l.metrics.scale
	l.mouse_y = 100.0 * l.metrics.scale
	l.is_fullscreen = false
	l.tab_bar_hovered = false
	l.tab_bar_hover = {kind = .None, tab_idx = -1}
	l.tab_bar_force = false
	l.tab_bar_reveal_timer = 0.0
	l.tab_bar_anim_t = 1.0
	l.tab_scroll_offset = 0.0
}

layout_tab_bar_clamp_scroll :: proc(l: ^Layout_State, tab_count: int, pill_w: f32 = 0) {
	if l == nil do return
	g := tab_bar_geometry(l, pill_w)
	total_tabs_w := tab_bar_slot_left(g, &l.tab_leads, tab_count - 1) + g.tab_w + l.tab_trailing_pad if tab_count > 0 else f32(0)
	avail_w := max(40.0 * l.metrics.scale, g.tabs_end_x - g.tabs_x)
	max_scroll := max(0.0, total_tabs_w - avail_w)
	l.tab_scroll_offset = clamp(l.tab_scroll_offset, 0.0, max_scroll)
}

layout_tab_bar_ensure_visible :: proc(l: ^Layout_State, tab_idx: int, tab_count: int, pill_w: f32 = 0) {
	if l == nil || tab_idx < 0 do return
	g := tab_bar_geometry(l, pill_w)
	tab_left := tab_bar_slot_left(g, &l.tab_leads, tab_idx)
	tab_right := tab_left + g.tab_w
	avail_w := max(40.0 * l.metrics.scale, g.tabs_end_x - g.tabs_x)

	if tab_left < l.tab_scroll_offset {
		l.tab_scroll_offset = tab_left
	} else if tab_right > l.tab_scroll_offset + avail_w {
		l.tab_scroll_offset = tab_right - avail_w
	}
	layout_tab_bar_clamp_scroll(l, tab_count, pill_w)
}

layout_set_scale :: proc(l: ^Layout_State, scale: f32) {
	if l == nil do return
	prev_cell_w := l.metrics.cell_w
	prev_cell_h := l.metrics.cell_h
	prev_ui_cell_w := l.metrics.ui_cell_w
	prev_ui_cell_h := l.metrics.ui_cell_h
	prev_ui_atlas := l.metrics.ui_atlas
	prev_pad_x := l.metrics.pane_pad_x / l.metrics.scale if l.metrics.scale > 0 else DEFAULT_PANE_PAD_X
	prev_pad_y := l.metrics.pane_pad_y / l.metrics.scale if l.metrics.scale > 0 else DEFAULT_PANE_PAD_Y
	prev_pane_opacity := l.metrics.pane_opacity
	l.metrics = visual_metrics_make(scale, prev_pad_x, prev_pad_y, prev_pane_opacity)
	if prev_cell_w > 0 do l.metrics.cell_w = prev_cell_w
	if prev_cell_h > 0 do l.metrics.cell_h = prev_cell_h
	if prev_ui_cell_w > 0 do l.metrics.ui_cell_w = prev_ui_cell_w
	if prev_ui_cell_h > 0 do l.metrics.ui_cell_h = prev_ui_cell_h
	if prev_ui_atlas != nil do l.metrics.ui_atlas = prev_ui_atlas
}

layout_update :: proc(l: ^Layout_State, dt: f32) {
	if l == nil do return

	if l.tab_bar_reveal_timer > 0.0 {
		l.tab_bar_reveal_timer = max(0.0, l.tab_bar_reveal_timer - dt)
	}

	should_show := !l.is_fullscreen || (l.mouse_y <= l.metrics.auto_hide_trigger_y) || l.tab_bar_force || l.tab_bar_hovered || (l.tab_bar_reveal_timer > 0.0)
	target_t: f32 = 1.0 if should_show else 0.0

	// Smooth animation interpolation
	speed: f32 = 12.0
	if l.tab_bar_anim_t < target_t {
		l.tab_bar_anim_t = min(target_t, l.tab_bar_anim_t + speed * dt)
	} else if l.tab_bar_anim_t > target_t {
		l.tab_bar_anim_t = max(target_t, l.tab_bar_anim_t - speed * dt)
	}

	// Smooth drop-snap spring settling when tab drag is released
	if l.tab_drag.drop_animating {
		snap_speed: f32 = 24.0
		decay := clamp(dt * snap_speed, 0.0, 1.0)
		l.tab_drag.drop_offset_x += (0.0 - l.tab_drag.drop_offset_x) * decay
		if abs(l.tab_drag.drop_offset_x) < 0.5 {
			l.tab_drag.drop_offset_x = 0.0
			l.tab_drag.drop_animating = false
			l.tab_drag.drop_tab_idx = -1
		}
	}
}

// layout_compute_content_area returns the outer bounding rect for terminal panes
// Invariant: In windowed mode, content area strictly lives below the top tab bar.
// In fullscreen mode, content area fills the entire screen so terminal panes have full height.
layout_compute_content_area :: proc(l: ^Layout_State) -> [4]f32 {
	if l == nil do return {0, 0, 0, 0}
	m := l.metrics.window_margin
	if l.is_fullscreen {
		return {
			m,
			m,
			max(1.0, l.screen_w - 2.0 * m),
			max(1.0, l.screen_h - 2.0 * m),
		}
	}
	top_y := l.metrics.tab_bar_height
	top_gap := 4.0 * l.metrics.scale
	y := top_y + top_gap
	return {
		m,
		y,
		max(1.0, l.screen_w - 2.0 * m),
		max(1.0, l.screen_h - y - m),
	}
}

// layout_compute_tab_bar_rect returns the top bar bounds across the window header
layout_compute_tab_bar_rect :: proc(l: ^Layout_State) -> [4]f32 {
	if l == nil do return {0, 0, 0, 0}
	return {0, 0, l.screen_w, l.metrics.tab_bar_height}
}

// layout_split_tree_with_uniform_gaps distributes target_rect recursively ensuring
// the gap between adjacent child panes equals PANE_GAP (which equals WINDOW_MARGIN).
layout_split_tree_with_uniform_gaps :: proc(node: ^splits.Split_Node, target_rect: [4]f32, gap: f32 = PANE_GAP) {
	splits.split_layout_uniform_gaps(node, target_rect, gap)
}
