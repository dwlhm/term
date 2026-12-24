package term

// Identity pill props (chrome-on-demand 9a): the active tab's group and title in the top bar.
// Part of Tier 3 Application Shell (src/app/term/*).

import comp "../../../packages/ui/components"
import tabs_feat "../../features/tabs"

// top_bar_reveal: the fullscreen slide-in of the top bar. Windowed, it is always shown.
top_bar_reveal :: proc(layout: ^Layout_State) -> (offset_y, alpha: f32, interactive: bool) {
	if !layout.is_fullscreen do return 0, 1, true
	s := layout.metrics.scale
	offset_y = -(1.0 - layout.tab_bar_anim_t) * (layout.metrics.tab_bar_height + 6.0 * s)
	return offset_y, layout.tab_bar_anim_t, layout.tab_bar_anim_t > 0.5
}

identity_pill_view_props :: proc(layout: ^Layout_State, tabs: ^tabs_feat.Tabs_Manager) -> (props: comp.Identity_Pill_Props, ok: bool) {
	if layout == nil || tabs == nil || layout.tab_bar_anim_t <= 0.001 do return {}, false
	active_idx, entry := tabs_feat.tabs_manager_get_active(tabs)
	if entry == nil do return {}, false

	offset_y, alpha, interactive := top_bar_reveal(layout)
	props = comp.Identity_Pill_Props{
		screen_w          = layout.screen_w,
		bar_h             = layout.metrics.tab_bar_height,
		offset_y          = offset_y,
		alpha             = alpha,
		scale             = layout.metrics.scale,
		interactive       = interactive,
		is_fullscreen     = layout.is_fullscreen,
		traffic_clearance = layout.metrics.traffic_clearance,
		window_margin     = layout.metrics.window_margin,
		title             = tabs_feat.tabs_manager_display_title(tabs, active_idx),
		hovered           = layout.top_bar_hover,
		measure           = metrics_text_measure(&layout.metrics),
	}
	if g := tabs_feat.tabs_manager_find_group(tabs, entry.group_id); g != nil {
		props.group_name = tabs_feat.group_name(g)
		props.group_color = g.color
	}
	return props, true
}
