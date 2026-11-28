package term

// Reorder while a tab is dragged along the strip (the tab moves between neighbours).
// Part of Tier 3 Application Shell (src/app/term/*).

import tabs_feat "../../features/tabs"

// _tab_drag_evaluate_reorder steps past a neighbour once the card is half way over its slot.
// Steps are the real slot distances, so a group label between two tabs is crossed like any gap.
_tab_drag_evaluate_reorder :: proc(app: ^Term_App, dx: f32, g: Tab_Bar_Geometry) {
	d := &app.layout.tab_drag
	cur_idx := d.tab_idx
	count := len(app.tabs_mgr.entries)
	leads := &app.layout.tab_leads

	if cur_idx + 1 < count {
		step := tab_bar_slot_left(g, leads, cur_idx + 1) - tab_bar_slot_left(g, leads, cur_idx)
		if dx > step * 0.5 && tabs_feat.tabs_manager_move_tab(&app.tabs_mgr, cur_idx, cur_idx + 1) {
			d.tab_idx = cur_idx + 1
			d.start_mx += step
			d.offset_x -= step
			return
		}
	}
	if cur_idx - 1 >= 0 {
		step := tab_bar_slot_left(g, leads, cur_idx) - tab_bar_slot_left(g, leads, cur_idx - 1)
		if dx < -step * 0.5 && tabs_feat.tabs_manager_move_tab(&app.tabs_mgr, cur_idx, cur_idx - 1) {
			d.tab_idx = cur_idx - 1
			d.start_mx -= step
			d.offset_x += step
		}
	}
}
