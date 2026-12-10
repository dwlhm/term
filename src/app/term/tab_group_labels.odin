package term

// Group labels in the tab strip (SS-29 G1): one label per group with tabs, placed before its
// first tab. A click on a label focuses the group's last active tab.
// Part of Tier 3 Application Shell (src/app/term/*).

import comp "../../../packages/ui/components"
import tabs_feat "../../features/tabs"

// tab_group_label_props fills groups_buf with a label per group that has tabs, in strip order.
// Group status is joined from the per-tab facts already computed this frame.
tab_group_label_props :: proc(
	tabs: ^tabs_feat.Tabs_Manager,
	tab_facts: []Tab_Facts,
	groups_buf: ^[comp.MAX_RESOLVED_TABS]comp.Group_Label_Props,
) -> int {
	if tabs == nil || groups_buf == nil do return 0
	count := 0
	for &tab, i in tabs.entries {
		if tab.group_id == 0 || _group_seen_before(tabs, i) do continue
		if count >= comp.MAX_RESOLVED_TABS do break
		g := tabs_feat.tabs_manager_find_group(tabs, tab.group_id)
		if g == nil do continue
		last := i
		status := tabs_feat.Group_Status.Idle
		for j := i; j < len(tabs.entries); j += 1 {
			if tabs.entries[j].group_id != g.id do continue
			last = j
			if j < len(tab_facts) {
				status = tabs_feat.group_status_join(status, tab_facts[j].status)
			}
		}
		groups_buf[count] = comp.Group_Label_Props{
			id        = g.id,
			first_tab = i,
			last_tab  = last,
			name      = tabs_feat.group_name(g),
			color     = g.color,
			status    = tab_group_label_status(status),
			active    = _group_holds_active(tabs, g.id),
		}
		count += 1
	}
	return count
}

@(private = "file")
_group_seen_before :: proc(tabs: ^tabs_feat.Tabs_Manager, idx: int) -> bool {
	gid := tabs.entries[idx].group_id
	for j in 0..<idx do if tabs.entries[j].group_id == gid do return true
	return false
}

@(private = "file")
_group_holds_active :: proc(tabs: ^tabs_feat.Tabs_Manager, gid: u32) -> bool {
	return tabs.active_idx >= 0 && tabs.active_idx < len(tabs.entries) && tabs.entries[tabs.active_idx].group_id == gid
}

tab_group_label_status :: proc(s: tabs_feat.Group_Status) -> comp.Group_Label_Status {
	switch s {
	case .Idle:    return .Idle
	case .Done:    return .Done
	case .Running: return .Running
	case .Waiting: return .Waiting
	case .Failed:  return .Failed
	}
	return .Idle
}

// app_group_focus selects the group's last active tab, or its first tab when that one is gone.
app_group_focus :: proc(app: ^Term_App, gid: u32) {
	if app == nil do return
	g := tabs_feat.tabs_manager_find_group(&app.tabs_mgr, gid)
	if g == nil do return
	first := -1
	for &tab, i in app.tabs_mgr.entries {
		if tab.group_id != gid do continue
		if tab.id == g.last_active_tab_id {
			app_select_tab(app, i)
			return
		}
		if first < 0 do first = i
	}
	if first >= 0 do app_select_tab(app, first)
}
