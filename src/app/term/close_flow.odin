package term

// Closing tabs or a pane never ends a running program unasked: it goes
// through the quit flow's machinery (quit_flow.odin) with a narrower scope.
// A shell idle at its prompt closes at once; otherwise the dialog lists the
// running programs, each kept by default (it becomes a background session).
// app_close_tab / app_close_pane (actions.odin) are what runs once decided.

import "core:fmt"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"

// app_request_close_tabs closes the tabs at idxs, asking first about what
// runs in them (one dialog for all of them).
app_request_close_tabs :: proc(app: ^Term_App, idxs: ..int) {
	if app == nil || app.quit.phase != .Idle do return
	app.quit.kind, app.quit.tab_n, app.quit.group_id = .Close_Tabs, 0, 0
	for i in idxs {
		if i < 0 || i >= len(app.tabs_mgr.entries) || app.quit.tab_n >= APP_CLOSE_MAX_TABS do continue
		app.quit.tab_ids[app.quit.tab_n] = app.tabs_mgr.entries[i].id
		app.quit.tab_n += 1
	}
	if app.quit.tab_n > 0 do _close_start(app)
}

// app_request_close_group closes every tab of the group and then the group, asking first about
// what runs in them. A group of more than APP_CLOSE_MAX_TABS tabs keeps the rest and stays.
app_request_close_group :: proc(app: ^Term_App, group_id: u32) {
	if app == nil || app.quit.phase != .Idle || tabs_feat.tabs_manager_find_group(&app.tabs_mgr, group_id) == nil do return
	app.quit.kind, app.quit.tab_n, app.quit.group_id = .Close_Tabs, 0, group_id
	for &tab in app.tabs_mgr.entries {
		if tab.group_id != group_id || app.quit.tab_n >= APP_CLOSE_MAX_TABS do continue
		app.quit.tab_ids[app.quit.tab_n] = tab.id
		app.quit.tab_n += 1
	}
	_close_start(app)
}

// app_request_kill_session ends a background session of this machine, always asking first.
// Its program runs unseen, so the dialog names it.
app_request_kill_session :: proc(app: ^Term_App, id: u32) {
	ids := [1]u32{id}
	app_request_kill_sessions(app, ids[:])
}

// app_request_kill_sessions ends one or more local background sessions in a single
// confirmation dialog, deduplicating IDs and ignoring unknown or remote sessions.
app_request_kill_sessions :: proc(app: ^Term_App, ids: []u32) {
	if app == nil || app.quit.phase != .Idle || len(ids) == 0 do return
	n := 0
	for id in ids {
		if id == 0 || n >= APP_QUIT_MAX do continue
		dup := false
		for k in 0 ..< n do if app.quit.candidates[k].id == id { dup = true; break }
		if dup do continue
		entry := sess_feat.session_registry_find(&app.session_reg, id, "")
		if entry == nil do continue
		app.quit.candidates[n] = {
			id     = id,
			title  = entry.title if entry.title.len > 0 else entry.process,
			detail = entry.status if entry.status.len > 0 else entry.cwd,
		}
		n += 1
	}
	if n == 0 do return
	app.quit.kind = .Kill_Session
	app.quit.session_id = app.quit.candidates[0].id
	app.quit.count = n
	app.quit.phase = .Asking
	quit_dialog_open(&app.quit.dialog)
}

// app_kill_session_finish runs once the kill is confirmed.
app_kill_session_finish :: proc(app: ^Term_App) {
	n := min(app.quit.count, APP_QUIT_MAX)
	ids: [APP_QUIT_MAX]u32
	if n > 0 {
		for i in 0 ..< n do ids[i] = app.quit.candidates[i].id
	} else if app.quit.session_id != 0 {
		ids[0] = app.quit.session_id
		n = 1
	}
	// Keep kind/candidates intact while the dialog fades out.
	app.quit.phase = .Idle
	quit_dialog_close(&app.quit.dialog)
	for i in 0 ..< n {
		id := ids[i]
		if !client_feat.client_kill(&app.clients.local, id) {
			fmt.eprintfln("term: session %d was not killed: the request queue to the session core is full", id)
			continue
		}
		_ = sess_feat.session_registry_remove(&app.session_reg, id, "")
	}
}

// app_request_close_pane closes one pane, asking first if a program runs in it.
app_request_close_pane :: proc(app: ^Term_App, pane_id: u32) {
	if app == nil || app.quit.phase != .Idle || pane_id == 0 do return
	app.quit.kind, app.quit.pane_id = .Close_Pane, pane_id
	_close_start(app)
}

// app_pane_in_end_scope: the running flow ends pane_id (Quit: every pane).
app_pane_in_end_scope :: proc(app: ^Term_App, pane_id: u32) -> bool {
	switch app.quit.kind {
	case .Quit:       return true
	case .Close_Pane: return pane_id == app.quit.pane_id
	case .Kill_Session: return false // no pane shows it
	case .Close_Tabs:
		t := app_tab_of_pane(app, pane_id)
		if t < 0 do return false
		for id in app.quit.tab_ids[:app.quit.tab_n] do if app.tabs_mgr.entries[t].id == id do return true
	}
	return false
}

// app_close_finish keeps the chosen sessions running in the background, then
// closes the tabs or the pane, which ends the rest.
app_close_finish :: proc(app: ^Term_App) {
	for &p in app.mux.panes {
		if p.kind != .Terminal || p.session == nil || p.surface_id != 0 || !app_pane_in_end_scope(app, p.id) do continue
		// Kept ones go to the background here; a peer's is only ever released.
		id, peer := client_feat.client_set_session(&app.clients, p.session)
		if peer == "" && !app_quit_kept(app, id) do continue
		sess_feat.session_provider_release(&app.mux.provider, p.session, false)
		p.session = nil
	}
	kind, pane_id, group_id := app.quit.kind, app.quit.pane_id, app.quit.group_id
	ids, n := app.quit.tab_ids, app.quit.tab_n
	// Keep kind/candidates intact while the dialog fades out.
	app.quit.phase = .Idle
	quit_dialog_close(&app.quit.dialog)
	if kind == .Close_Pane {
		app_close_pane(app, pane_id)
		return
	}
	for id in ids[:n] do app_close_tab(app, tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, id))
	// A tab that joined the group while the dialog was open keeps it.
	if group_id != 0 && tabs_feat.tabs_manager_tab_count_for_group(&app.tabs_mgr, group_id) == 0 {
		_ = tabs_feat.tabs_manager_remove_group(&app.tabs_mgr, group_id)
	}
}

// end_dialog_words: the dialog's title and primary button for the flow.
end_dialog_words :: proc(q: ^App_Quit_State) -> (title, action: string) {
	switch q.kind {
	case .Quit:       return "Quit Term?", "Quit"
	case .Close_Pane: return "Close Pane?", "Close"
	case .Kill_Session:
		return "Kill Background Session?" if q.count <= 1 else "Kill Background Sessions?", "Kill"
	case .Close_Tabs:
		if q.group_id != 0 do return "Close Group?", "Close"
		return "Close Tab?" if q.tab_n == 1 else "Close Tabs?", "Close"
	}
	return "Quit Term?", "Quit"
}

@(private = "file")
_close_start :: proc(app: ^Term_App) {
	for &p in app.mux.panes {
		if p.kind == .Terminal && p.session != nil && p.surface_id == 0 && app_pane_in_end_scope(app, p.id) {
			app_end_flow_start(app)
			return
		}
	}
	app_close_finish(app) // nothing runs there: surfaces or exited panes only
}
