package term

// Quit (⌘Q, Dock Quit, window close, `term quit`) and close (a tab, tabs, a
// pane: close_flow.odin) share one flow: sessions in its scope end unless the
// user keeps them. With no CLI/TUI running in
// any of them, Term quits at once and kills them. Otherwise the quit dialog
// asks, per running program, "keep running" (it becomes a background session)
// or "kill". Background sessions are never touched, except the one a person asks
// to kill (app_request_kill_session), in the same dialog. A viewer that dies
// (crash, SIGTERM) kills nothing: its sessions stay in the core.

import "core:time"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import proto "../../../packages/session_wire"
import hl "../../../packages/headless"
import "core:os"
import rt "../../features/session_runtime"
APP_QUIT_MAX     :: 64
APP_QUIT_WAIT_MS :: 500 // how long quit waits for the core's fresh foreground info

Quit_Phase :: enum u8 { Idle, Waiting, Asking }

// End_Kind: what the flow ends. Quit: every shown session, then Term.
// Close_Tabs / Close_Pane: the sessions of those tabs (by stable tab id) or
// of that pane, then the tabs or pane. Kill_Session: one background session.
End_Kind :: enum u8 { Quit, Close_Tabs, Close_Pane, Kill_Session }
APP_CLOSE_MAX_TABS :: 64

Quit_Candidate :: struct {
	id:     u32,
	keep:   bool,
	title:  sess_feat.Registry_Text,
	detail: sess_feat.Registry_Text,
}

App_Quit_State :: struct {
	phase:      Quit_Phase,
	due_ns:     i64,
	candidates: [APP_QUIT_MAX]Quit_Candidate,
	count:      int,
	dialog:     Quit_Dialog_State,
	kind:       End_Kind,
	tab_ids:    [APP_CLOSE_MAX_TABS]u32,
	tab_n:      int,
	group_id:   u32, // Close_Tabs: the group those tabs are, removed with them (0 = none)
	pane_id:    u32,
	session_id: u32, // Kill_Session
}

app_request_quit_flow :: proc(app: ^Term_App) {
	if app == nil || app.quit.phase != .Idle do return
	app_peek_close(app) // a background session: quitting does not end it
	app.quit.kind = .Quit
	if app.role == .Standalone || !_any_shown(app) {
		app_quit_finish(app)
		return
	}
	app_end_flow_start(app)
}

// app_end_flow_start asks the core what runs in the scope (app.quit.kind…),
// then decides: end at once, or open the dialog.
app_end_flow_start :: proc(app: ^Term_App) {
	app.quit.count = 0
	app.quit.phase = .Waiting
	app.quit.due_ns = time.tick_now()._nsec + APP_QUIT_WAIT_MS * 1_000_000
	if !client_feat.client_list(&app.clients.local) do _decide(app, false)
}

// app_quit_note_row records a shown session's row while the flow waits for
// them; rows of sessions outside its scope are not asked about.
app_quit_note_row :: proc(app: ^Term_App, row: proto.Session_Row) {
	if app.quit.phase != .Waiting || !row.active || !_session_in_scope(app, row.id) do return
	for i in 0..<app.quit.count do if app.quit.candidates[i].id == row.id do return
	if app.quit.count >= APP_QUIT_MAX do return
	c := &app.quit.candidates[app.quit.count]
	c^ = {id = row.id, keep = true}
	c.title.len = copy(c.title.buf[:], row.title if len(row.title) > 0 else row.process)
	c.detail.len = copy(c.detail.buf[:], row.status if len(row.status) > 0 else row.cwd)
	app.quit.count += 1
}

// app_quit_rows_arrived: the core answered LIST, every shown row has been noted.
app_quit_rows_arrived :: proc(app: ^Term_App) {
	if app.quit.phase == .Waiting do _decide(app, true)
}

// app_quit_tick decides without the core's answer once the wait is over.
app_quit_tick :: proc(app: ^Term_App) {
	if app.quit.phase == .Waiting && time.tick_now()._nsec >= app.quit.due_ns do _decide(app, false)
}

// app_quit_wait_ms is the event-loop timeout while quit waits (-1 otherwise).
app_quit_wait_ms :: proc(app: ^Term_App) -> i32 {
	if app.quit.phase != .Waiting do return -1
	return max(1, i32((app.quit.due_ns - time.tick_now()._nsec) / 1_000_000) + 1)
}

// _decide: answered = the core listed what runs. Without its answer nothing
// is known to be idle, so every shown session is asked about (default keep).
@(private = "file")
_decide :: proc(app: ^Term_App, answered: bool) {
	if !answered do _note_every_shown(app)
	if app.quit.count == 0 {
		app_quit_finish(app)
		return
	}
	app.quit.phase = .Asking
	quit_dialog_open(&app.quit.dialog)
}

app_quit_cancel :: proc(app: ^Term_App) {
	// Keep candidates/kind intact while the dialog fades out so its height and
	// content stay frozen; the next flow resets count and kind on start.
	app.quit.phase = .Idle
	quit_dialog_close(&app.quit.dialog)
}

// app_quit_finish ends the scope's sessions except the kept ones, then quits
// (or closes the tabs / pane).
app_quit_finish :: proc(app: ^Term_App) {
	switch app.quit.kind {
	case .Quit:
	case .Close_Tabs, .Close_Pane:
		app_close_finish(app)
		return
	case .Kill_Session:
		app_kill_session_finish(app)
		return
	}
	for &p in app.mux.panes {
		if p.session == nil do continue
		id, peer := client_feat.client_set_session(&app.clients, p.session)
		sess_feat.session_provider_release(&app.mux.provider, p.session, peer == "" && !_kept(app, id))
		p.session = nil
	}
	app.quit.phase = .Idle
	quit_dialog_close(&app.quit.dialog)
	app_request_quit(app)
}

// app_quit_kept: the user chose to keep session id running.
app_quit_kept :: proc(app: ^Term_App, id: u32) -> bool { return _kept(app, id) }

@(private = "file")
_kept :: proc(app: ^Term_App, id: u32) -> bool {
	if app.quit.phase != .Asking do return false
	for i in 0..<app.quit.count do if app.quit.candidates[i].id == id do return app.quit.candidates[i].keep
	return false
}

@(private = "file")
_note_every_shown :: proc(app: ^Term_App) {
	for &p in app.mux.panes {
		if p.kind != .Terminal || p.session == nil || !app_pane_in_end_scope(app, p.id) do continue
		id, peer := client_feat.client_set_session(&app.clients, p.session)
		if id == 0 || peer != "" do continue // a peer's session is not ended, so not asked about
		title_buf: [256]u8
		app_quit_note_row(app, {id = id, state = .Running, active = true, status = "no answer from the session core",
			title = hl.session_resolve_title(p.session, title_buf[:], os.get_env(rt.HOME_ENV, context.temp_allocator))})
	}
}

// _session_in_scope: session id is shown in a pane the flow ends.
@(private = "file")
_session_in_scope :: proc(app: ^Term_App, id: u32) -> bool {
	if app.quit.kind == .Quit do return true
	for &p in app.mux.panes {
		if p.session == nil || !app_pane_in_end_scope(app, p.id) do continue
		if sid, peer := client_feat.client_set_session(&app.clients, p.session); sid == id && peer == "" do return true
	}
	return false
}

@(private = "file")
_any_shown :: proc(app: ^Term_App) -> bool {
	for &p in app.mux.panes do if p.kind == .Terminal && p.session != nil do return true
	return false
}

// app_quit_candidates is the dialog's view of what quit is asking about.
app_quit_candidates :: proc(app: ^Term_App) -> []Quit_Candidate {
	return app.quit.candidates[:app.quit.count]
}
