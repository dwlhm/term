package term

// Status a tab group shows: the highest status among the panes of its tabs.
// Part of Tier 3 Application Shell (src/app/term/*).

import chrome_splits "../../../packages/ui/splits"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

app_tab_status :: proc(tab: ^tabs_feat.Tab_Entry, mux: ^mux_feat.Multiplexer) -> tabs_feat.Group_Status {
	status := tabs_feat.Group_Status.Idle
	if tab == nil || mux == nil do return status
	pane_ids := make([dynamic]u32, context.temp_allocator)
	app_tab_pane_ids(tab, &pane_ids)
	for pid in pane_ids {
		p := mux_feat.multiplexer_get_pane(mux, pid)
		if p == nil || p.session == nil do continue
		status = tabs_feat.group_status_join(status, tabs_feat.group_status_of(app_pane_facts(p.session)))
	}
	return status
}

app_group_status :: proc(tabs: ^tabs_feat.Tabs_Manager, mux: ^mux_feat.Multiplexer, group_id: u32) -> tabs_feat.Group_Status {
	status := tabs_feat.Group_Status.Idle
	if mux == nil do return status
	for &tab in tabs.entries {
		if tab.group_id != group_id do continue
		status = tabs_feat.group_status_join(status, app_tab_status(&tab, mux))
	}
	return status
}

app_pane_facts :: proc(sess: ^sess_feat.Terminal_Session) -> tabs_feat.Pane_Facts {
	alive, exit_code := sess_feat.session_is_alive(sess)
	return tabs_feat.Pane_Facts{
		alive         = alive,
		exit_code     = exit_code,
		program_error = sess.program_status.state == .Error,
		blocked       = sess.program_status.state == .Blocked,
		notified      = sess.has_notification,
		running       = sess_feat.session_is_running_job(sess),
	}
}

// app_tab_pane_ids appends every pane of a tab; a tab without a split tree shows its active pane.
app_tab_pane_ids :: proc(tab: ^tabs_feat.Tab_Entry, out: ^[dynamic]u32) {
	if tab.split_tree == nil {
		append(out, tab.active_pane_id)
		return
	}
	chrome_splits.split_tree_collect_pane_ids(tab.split_tree, out)
}
