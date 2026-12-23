package term

// Closing tabs or a pane never ends a running program unasked: it goes
// through the quit flow's machinery (quit_flow.odin) with a narrower scope.
// A shell idle at its prompt closes at once; otherwise the dialog lists the
// running programs, each kept by default (it becomes a background session).
// app_close_tab / app_close_pane (actions.odin) are what runs once decided.

import sess_feat "../../features/session"
import client_feat "../../features/session_client"

// app_request_close_tabs closes the tabs at idxs, asking first about what
// runs in them (one dialog for all of them).
app_request_close_tabs :: proc(app: ^Term_App, idxs: ..int) {
	if app == nil || app.quit.phase != .Idle do return
	app.quit.kind, app.quit.tab_n = .Close_Tabs, 0
	for i in idxs {
		if i < 0 || i >= len(app.tabs_mgr.entries) || app.quit.tab_n >= APP_CLOSE_MAX_TABS do continue
		app.quit.tab_ids[app.quit.tab_n] = app.tabs_mgr.entries[i].id
		app.quit.tab_n += 1
	}
	if app.quit.tab_n > 0 do _close_start(app)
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
	kind, pane_id := app.quit.kind, app.quit.pane_id
	ids, n := app.quit.tab_ids, app.quit.tab_n
	app.quit.phase, app.quit.kind = .Idle, .Quit
	quit_dialog_close(&app.quit.dialog)
	if kind == .Close_Pane {
		app_close_pane(app, pane_id)
		return
	}
	for id in ids[:n] {
		for &tab, i in app.tabs_mgr.entries {
			if tab.id != id do continue
			app_close_tab(app, i)
			break
		}
	}
}

// end_dialog_words: the dialog's title and primary button for the flow.
end_dialog_words :: proc(q: ^App_Quit_State) -> (title, action: string) {
	switch q.kind {
	case .Quit:       return "Quit Term?", "Quit"
	case .Close_Pane: return "Close Pane?", "Close"
	case .Close_Tabs: return "Close Tab?" if q.tab_n == 1 else "Close Tabs?", "Close"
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
