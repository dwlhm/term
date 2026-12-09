package term

// Status a tab group shows: the highest status among the panes of its tabs.
// Part of Tier 3 Application Shell (src/app/term/*).

import comp "../../../packages/ui/components"
import chrome_splits "../../../packages/ui/splits"
import extension "../../core/terminal/extension"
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

app_tab_unread :: proc(tab: ^tabs_feat.Tab_Entry, mux: ^mux_feat.Multiplexer) -> u32 {
	if tab == nil || mux == nil do return 0
	pane_ids := make([dynamic]u32, context.temp_allocator)
	app_tab_pane_ids(tab, &pane_ids)
	total: u32 = 0
	for pid in pane_ids {
		p := mux_feat.multiplexer_get_pane(mux, pid)
		if p == nil || p.session == nil do continue
		n := p.session.notify_unread
		if max(u32) - total < n {
			total = max(u32)
		} else {
			total += n
		}
	}
	return total
}

app_tab_blocked :: proc(tab: ^tabs_feat.Tab_Entry, mux: ^mux_feat.Multiplexer) -> bool {
	if tab == nil || mux == nil do return false
	pane_ids := make([dynamic]u32, context.temp_allocator)
	app_tab_pane_ids(tab, &pane_ids)
	for pid in pane_ids {
		p := mux_feat.multiplexer_get_pane(mux, pid)
		if p == nil || p.session == nil do continue
		if app_pane_facts(p.session).blocked do return true
	}
	return false
}

app_tab_progress_state :: proc(s: extension.Progress_State) -> comp.Tab_Progress_State {
	switch s {
	case .None:          return .None
	case .Normal:        return .Normal
	case .Error:         return .Error
	case .Indeterminate: return .Indeterminate
	case .Paused:        return .Paused
	}
	return .None
}

app_tab_progress :: proc(tab: ^tabs_feat.Tab_Entry, mux: ^mux_feat.Multiplexer) -> comp.Tab_Progress {
	if tab == nil || mux == nil do return {}
	if p := mux_feat.multiplexer_get_pane(mux, tab.active_pane_id); p != nil && p.session != nil {
		pr := p.session.term.progress
		if pr.state != .None {
			return comp.Tab_Progress{state = app_tab_progress_state(pr.state), value = pr.value}
		}
	}
	pane_ids := make([dynamic]u32, context.temp_allocator)
	app_tab_pane_ids(tab, &pane_ids)
	for pid in pane_ids {
		if pid == tab.active_pane_id do continue
		p := mux_feat.multiplexer_get_pane(mux, pid)
		if p == nil || p.session == nil do continue
		pr := p.session.term.progress
		if pr.state != .None {
			return comp.Tab_Progress{state = app_tab_progress_state(pr.state), value = pr.value}
		}
	}
	return {}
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
	if sess.core.has {
		c := sess.core
		at_rest := c.state == .Prompt || c.state == .Idle
		return tabs_feat.Pane_Facts{
			alive         = alive,
			exit_code     = exit_code,
			program_error = at_rest && c.finish_status == .Error,
			blocked       = c.state == .Blocked,
			notified      = sess.notify_unread > 0,
			running       = c.state == .Running,
			done          = at_rest && c.finish_status == .Ok && c.finish_seq > sess.core_seen_seq,
		}
	}
	return tabs_feat.Pane_Facts{
		alive         = alive,
		exit_code     = exit_code,
		program_error = sess.program_status.state == .Error,
		blocked       = sess.program_status.state == .Blocked,
		notified      = sess.notify_unread > 0,
		running       = sess_feat.session_is_running_job(sess),
	}
}

// app_mark_tab_seen marks every pane session in tab as having seen its current finish_seq and notifications.
app_mark_tab_seen :: proc(tab: ^tabs_feat.Tab_Entry, mux: ^mux_feat.Multiplexer) {
	if tab == nil || mux == nil do return
	pane_ids := make([dynamic]u32, context.temp_allocator)
	app_tab_pane_ids(tab, &pane_ids)
	for pid in pane_ids {
		if p := mux_feat.multiplexer_get_pane(mux, pid); p != nil && p.session != nil {
			if p.session.core.has {
				p.session.core_seen_seq = p.session.core.finish_seq
			}
			p.session.notify_unread = 0
		}
	}
}

// app_mark_active_tab_seen marks the active tab's panes as seen (finish_seq and unread notifications).
app_mark_active_tab_seen :: proc(tabs: ^tabs_feat.Tabs_Manager, mux: ^mux_feat.Multiplexer) {
	if tabs == nil || mux == nil do return
	_, active_tab := tabs_feat.tabs_manager_get_active(tabs)
	app_mark_tab_seen(active_tab, mux)
}

// app_tab_pane_ids appends every pane of a tab; a tab without a split tree shows its active pane.
app_tab_pane_ids :: proc(tab: ^tabs_feat.Tab_Entry, out: ^[dynamic]u32) {
	if tab.split_tree == nil {
		append(out, tab.active_pane_id)
		return
	}
	chrome_splits.split_tree_collect_pane_ids(tab.split_tree, out)
}
