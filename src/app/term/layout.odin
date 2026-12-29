package term

// Uniform Window Margin, Pane Gap, & Floating Pane Geometry Engine
// Part of Tier 3 Application Shell (src/app/term/*).
// Invariant: Window Outer Margin == Inner Pane Gap == WINDOW_MARGIN.

import splits "../../../packages/splits"

Layout_State :: struct {
	screen_w:             f32,
	screen_h:             f32,
	mouse_y:              f32,
	is_fullscreen:        bool,
	fullscreen_has_chrome: bool, // true on macOS non-native fullscreen where native traffic lights stay fused in the top bar
	top_bar_hovered:      bool,
	pill_hover:           Gui_Pill_Part, // the identity pill part under the mouse
	top_bar_force:        bool,
	top_bar_reveal_timer: f32, // Seconds to keep the top bar visible after an action in fullscreen
	top_bar_anim_t:       f32, // 0.0 (hidden) .. 1.0 (fully visible)
	metrics:              Visual_Metrics,
}

layout_init :: proc(l: ^Layout_State, scale: f32 = 1.0, pad_x: f32 = DEFAULT_PANE_PAD_X, pad_y: f32 = DEFAULT_PANE_PAD_Y, pane_opacity: f32 = 0.45) {
	if l == nil do return
	l.metrics = visual_metrics_make(scale, pad_x, pad_y, pane_opacity)
	l.screen_w = f32(DEFAULT_WINDOW_WIDTH) * l.metrics.scale
	l.screen_h = f32(DEFAULT_WINDOW_HEIGHT) * l.metrics.scale
	l.mouse_y = 100.0 * l.metrics.scale
	l.is_fullscreen = false
	l.fullscreen_has_chrome = false
	l.top_bar_hovered = false
	l.pill_hover = .None
	l.top_bar_force = false
	l.top_bar_reveal_timer = 0.0
	l.top_bar_anim_t = 1.0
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

// layout_bar_auto_hides reports whether the top bar hides off-screen in fullscreen
// (true on fullscreen modes without integrated window traffic lights).
layout_bar_auto_hides :: proc "contextless" (l: ^Layout_State) -> bool {
	return l != nil && l.is_fullscreen && !l.fullscreen_has_chrome
}

layout_update :: proc(l: ^Layout_State, dt: f32) {
	if l == nil do return

	if l.top_bar_reveal_timer > 0.0 {
		l.top_bar_reveal_timer = max(0.0, l.top_bar_reveal_timer - dt)
	}

	should_show := !layout_bar_auto_hides(l) || (l.mouse_y <= l.metrics.auto_hide_trigger_y) || l.top_bar_force || l.top_bar_hovered || (l.top_bar_reveal_timer > 0.0)
	target_t: f32 = 1.0 if should_show else 0.0

	// Smooth animation interpolation
	speed: f32 = 12.0
	if l.top_bar_anim_t < target_t {
		l.top_bar_anim_t = min(target_t, l.top_bar_anim_t + speed * dt)
	} else if l.top_bar_anim_t > target_t {
		l.top_bar_anim_t = max(target_t, l.top_bar_anim_t - speed * dt)
	}
}

// layout_compute_content_area returns the outer bounding rect for terminal panes
// Invariant: When the top bar is fixed (windowed or non-native fullscreen with
// fused traffic lights), content area strictly lives below the top bar.
// In auto-hiding fullscreen mode, content area fills the entire screen.
layout_compute_content_area :: proc(l: ^Layout_State) -> [4]f32 {
	if l == nil do return {0, 0, 0, 0}
	m := l.metrics.window_margin
	if layout_bar_auto_hides(l) {
		return {
			m,
			m,
			max(1.0, l.screen_w - 2.0 * m),
			max(1.0, l.screen_h - 2.0 * m),
		}
	}
	y := l.metrics.top_bar_height
	return {
		m,
		y,
		max(1.0, l.screen_w - 2.0 * m),
		max(1.0, l.screen_h - y - m),
	}
}

// layout_split_tree_with_uniform_gaps distributes target_rect recursively ensuring
// the gap between adjacent child panes equals PANE_GAP (which equals WINDOW_MARGIN).
layout_split_tree_with_uniform_gaps :: proc(node: ^splits.Split_Node, target_rect: [4]f32, gap: f32 = PANE_GAP) {
	splits.split_layout_uniform_gaps(node, target_rect, gap)
}
