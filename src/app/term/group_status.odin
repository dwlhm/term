package term

// Status a tab group shows: the highest status among the panes of its tabs.
// Part of Tier 3 Application Shell (src/app/term/*).

import chrome_splits "../../../packages/splits"
import terminal "../../../packages/vt"
import extension "../../../packages/vt/extension"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"
import hl "../../../packages/headless"

Tab_Progress_State :: enum u8 {
	None,
	Normal,
	Error,
	Indeterminate,
	Paused,
}

// Tab_Progress is the OSC 9;4 progress a tab reports: its active pane's, else the first pane's.
Tab_Progress :: struct {
	state: Tab_Progress_State,
	value: u8,
}

Tab_Facts :: struct {
	status:        tabs_feat.Group_Status,
	progress:      Tab_Progress,
	unread:        u32,
	blocked:       bool,
	working:       bool, // a pane's program is at work (app_session_working), not merely open
	first_pane_id: u32,
	pane_count:    int,
}

@(private = "file")
_Tab_Facts_Acc :: struct {
	mux:                 ^mux_feat.Multiplexer,
	active_pane_id:      u32,
	active_has_progress: bool,
	facts:               Tab_Facts,
}

app_tab_progress_state :: proc(s: extension.Progress_State) -> Tab_Progress_State {
	switch s {
	case .None:          return .None
	case .Normal:        return .Normal
	case .Error:         return .Error
	case .Indeterminate: return .Indeterminate
	case .Paused:        return .Paused
	}
	return .None
}

@(private = "file")
_tab_facts_visit_pane :: proc(acc: ^_Tab_Facts_Acc, pid: u32) {
	if acc.facts.first_pane_id == 0 do acc.facts.first_pane_id = pid
	acc.facts.pane_count += 1
	if acc.mux == nil do return
	p := mux_feat.multiplexer_get_pane(acc.mux, pid)
	if p == nil || p.session == nil do return

	pf := app_pane_facts(p.session)
	acc.facts.status = tabs_feat.group_status_join(acc.facts.status, tabs_feat.group_status_of(pf))
	if pf.blocked do acc.facts.blocked = true
	if app_session_working(p.session) do acc.facts.working = true

	n := p.session.notify_unread
	if max(u32) - acc.facts.unread < n {
		acc.facts.unread = max(u32)
	} else {
		acc.facts.unread += n
	}
	d := p.session.dropped_unread
	if max(u32) - acc.facts.unread < d {
		acc.facts.unread = max(u32)
	} else {
		acc.facts.unread += d
	}

	pr := p.session.term.progress
	if pr.state != .None {
		if pid == acc.active_pane_id {
			acc.facts.progress = Tab_Progress{
				state = app_tab_progress_state(pr.state),
				value = pr.value,
			}
			acc.active_has_progress = true
		} else if !acc.active_has_progress && acc.facts.progress.state == .None {
			acc.facts.progress = Tab_Progress{
				state = app_tab_progress_state(pr.state),
				value = pr.value,
			}
		}
	}
}

@(private = "file")
_tab_facts_walk :: proc(node: ^chrome_splits.Split_Node, acc: ^_Tab_Facts_Acc) {
	if node == nil do return
	if node.kind == .Leaf {
		_tab_facts_visit_pane(acc, node.pane_id)
		return
	}
	_tab_facts_walk(node.left, acc)
	_tab_facts_walk(node.right, acc)
}

// app_tab_facts walks a tab's panes once (zero allocations) and aggregates status, progress,
// saturating unread count, blocked flag, first leaf pane id, and pane count.
app_tab_facts :: proc(tab: ^tabs_feat.Tab_Entry, mux: ^mux_feat.Multiplexer) -> Tab_Facts {
	if tab == nil do return {}
	acc := _Tab_Facts_Acc{
		mux            = mux,
		active_pane_id = tab.active_pane_id,
		facts          = Tab_Facts{status = .Idle},
	}
	if tab.split_tree == nil {
		_tab_facts_visit_pane(&acc, tab.active_pane_id)
	} else {
		_tab_facts_walk(tab.split_tree, &acc)
	}
	return acc.facts
}

// app_group_status aggregates group status across a group's tabs (used by control socket group ls).
app_group_status :: proc(tabs: ^tabs_feat.Tabs_Manager, mux: ^mux_feat.Multiplexer, group_id: u32) -> tabs_feat.Group_Status {
	status := tabs_feat.Group_Status.Idle
	if tabs == nil || mux == nil do return status
	for &tab in tabs.entries {
		if tab.group_id != group_id do continue
		status = tabs_feat.group_status_join(status, app_tab_facts(&tab, mux).status)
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
			notified      = sess.notify_unread > 0 || sess.dropped_unread > 0,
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
		running       = hl.session_is_running_job(sess),
	}
}

// app_session_working reports whether sess's program is at work, as a spinner claims. Narrower
// than Pane_Facts.running, which any program but a shell is: an editor left open runs, but does
// not work. What the program says comes first, its progress (OSC 9;4) and then its status
// (OSC 7501). One that says nothing counts unless it has the whole screen.
app_session_working :: proc(sess: ^sess_feat.Terminal_Session) -> bool {
	if sess == nil do return false
	if alive, _ := sess_feat.session_is_alive(sess); !alive do return false
	facts := app_pane_facts(sess)
	if facts.blocked do return false // it waits for the person
	switch sess.term.progress.state {
	case .Normal, .Indeterminate: return true
	case .Error, .Paused:         return false
	case .None:
	}
	if !facts.running do return false
	reported := sess.program_status.state == .Working || (sess.core.has && sess.core.source == .Osc7501)
	return reported || !terminal.terminal_in_alt_screen(&sess.term)
}

@(private = "file")
_mark_pane_seen :: proc(mux: ^mux_feat.Multiplexer, pid: u32) {
	if p := mux_feat.multiplexer_get_pane(mux, pid); p != nil && p.session != nil {
		if p.session.core.has {
			p.session.core_seen_seq = p.session.core.finish_seq
		}
		p.session.notify_unread = 0
		p.session.dropped_unread = 0
	}
}

@(private = "file")
_mark_tree_seen :: proc(node: ^chrome_splits.Split_Node, mux: ^mux_feat.Multiplexer) {
	if node == nil do return
	if node.kind == .Leaf {
		_mark_pane_seen(mux, node.pane_id)
		return
	}
	_mark_tree_seen(node.left, mux)
	_mark_tree_seen(node.right, mux)
}

// app_mark_tab_seen marks every pane session in tab as having seen its current finish_seq and notifications.
// A minimized popup session was not looked at.
app_mark_tab_seen :: proc(tab: ^tabs_feat.Tab_Entry, mux: ^mux_feat.Multiplexer) {
	if tab == nil || mux == nil do return
	for &p in mux.panes do if mux_feat.pane_is_popup_session(&p) && p.popup.tab_id == tab.id && !p.is_minimized do _mark_pane_seen(mux, p.id)
	if tab.split_tree == nil {
		_mark_pane_seen(mux, tab.active_pane_id)
		return
	}
	_mark_tree_seen(tab.split_tree, mux)
}

// app_tab_notified_pane returns a pane of tab with a notification nobody saw yet, the last
// pane of several; nil without one. It looks at the panes app_mark_tab_seen marks.
app_tab_notified_pane :: proc(tab: ^tabs_feat.Tab_Entry, mux: ^mux_feat.Multiplexer) -> (found: ^mux_feat.Pane_Entry) {
	if tab == nil || mux == nil do return nil
	for &p in mux.panes {
		if p.session == nil || (p.session.notify_unread == 0 && p.session.dropped_unread == 0) do continue
		in_tab: bool
		if mux_feat.pane_is_popup_session(&p) {
			in_tab = p.popup.tab_id == tab.id && !p.is_minimized
		} else if tab.split_tree == nil {
			in_tab = p.id == tab.active_pane_id
		} else {
			in_tab = chrome_splits.split_tree_find_leaf(tab.split_tree, p.id) != nil
		}
		if in_tab do found = &p
	}
	return found
}

// app_tab_notified_session returns a session of tab with a notification nobody saw yet, the
// last pane's of several; nil without one. It looks at the panes app_mark_tab_seen marks.
app_tab_notified_session :: proc(tab: ^tabs_feat.Tab_Entry, mux: ^mux_feat.Multiplexer) -> (found: ^sess_feat.Terminal_Session) {
	p := app_tab_notified_pane(tab, mux)
	return p.session if p != nil else nil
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
