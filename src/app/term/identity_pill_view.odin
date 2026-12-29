package term

// Identity pill props (chrome-on-demand 9a): the active tab's group and title in the top bar.
// Part of Tier 3 Application Shell (src/app/term/*).

import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import client_feat "../../features/session_client"

// top_bar_reveal: the fullscreen slide-in of the top bar. Windowed (and non-native
// fullscreen with fused traffic lights), it is always shown.
top_bar_reveal :: proc(layout: ^Layout_State) -> (offset_y, alpha: f32, interactive: bool) {
	if !layout_bar_auto_hides(layout) do return 0, 1, true
	s := layout.metrics.scale
	offset_y = -(1.0 - layout.top_bar_anim_t) * (layout.metrics.top_bar_height + 6.0 * s)
	return offset_y, layout.top_bar_anim_t, layout.top_bar_anim_t > 0.5
}

// identity_pill_view_props maps Term's layout and active tab onto logical-pixel pill props.
// density is physical pixels per logical one (layout.metrics are physical pixels).
identity_pill_view_props :: proc(
	layout: ^Layout_State,
	tabs: ^tabs_feat.Tabs_Manager,
	density: f32 = 1.0,
	hovered: Gui_Pill_Part = .None,
	window_focused := true,
	mux: ^mux_feat.Multiplexer = nil,
	clients: ^client_feat.Client_Set = nil,
) -> (props: Gui_Pill_Props, ok: bool) {
	if layout == nil || tabs == nil || layout.top_bar_anim_t <= 0.001 do return {}, false
	active_idx, entry := tabs_feat.tabs_manager_get_active(tabs)
	if entry == nil do return {}, false

	s := max(f32(1.0), density)
	offset_y, alpha, interactive := top_bar_reveal(layout)
	props = Gui_Pill_Props {
		screen_w          = layout.screen_w / s,
		bar_h             = layout.metrics.top_bar_height / s,
		offset_y          = offset_y / s,
		alpha             = alpha,
		interactive       = interactive,
		is_fullscreen     = layout_bar_auto_hides(layout),
		traffic_clearance = layout.metrics.traffic_clearance / s,
		window_margin     = layout.metrics.window_margin / s,
		title             = tab_peer_display_title(tabs, mux, clients, active_idx),
		hovered           = hovered,
		dimmed            = !window_focused,
	}
	if g := tabs_feat.tabs_manager_find_group(tabs, entry.group_id); g != nil {
		props.group_name = tabs_feat.group_name(g)
		props.group_color = gui_pill_rgba_f32(g.color)
	}
	return props, true
}
