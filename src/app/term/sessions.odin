package term

// The viewer's side of sessions: programs run in the session core; panes show
// them through the session client. Detach = stop showing (the program keeps
// running in the background), attach = show a background session again.

import "core:fmt"
import chrome_splits "../../../packages/splits"
import damage "../../../packages/vt/damage"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"
import proto "../../../packages/session_wire"
import hl "../../../packages/headless"
// app_sessions_poll applies what the core reported; true when the UI changed.
app_sessions_poll :: proc(app: ^Term_App) -> (dirty: bool) {
	dirty = client_feat.client_set_retry(&app.clients) // a lost peer came back
	peer_link_changed := dirty
	ev: client_feat.Set_Event
	for client_feat.client_set_poll(&app.clients, &ev) {
		// Every held core's sessions go to their panes and the background
		// pill; the quit dialog is this machine's (a peer's is never ended).
		local := ev.peer == ""
		switch ev.kind {
		case .None, .Attached, .Ok:
		case .Failed, .Closed:
			dirty = true // the program is gone: reaping closes its pane
		case .Row:
			dirty |= _apply_row(app, ev.row, ev.peer)
		case .Removed:
			dirty |= sess_feat.session_registry_remove(&app.session_reg, ev.id, ev.peer)
		case .Sessions:
			for _ in 0..<ev.count {
				row := proto.dec_row(&ev.sessions)
				if !ev.sessions.ok do break
				dirty |= _apply_row(app, row, ev.peer)
			}
			if local {
				app_quit_rows_arrived(app)
				app_startup_overview_check(app)
			}
		case .Core_Lost:
			// A peer's client tried again in client_set_poll: linked, it lists
			// its sessions again; lost, client_set_retry links it later. Its
			// background sessions are out of reach either way until listed.
			// Only this machine's core ends the app.
			if !local {
				_ = sess_feat.session_registry_remove_peer(&app.session_reg, ev.peer)
				peer_link_changed = true
			}
			if local && !client_feat.client_reconnect(&app.clients.local) {
				fmt.eprintln("term: lost the session core and could not reach a new one")
				app_request_quit(app)
			}
			dirty = true
		}
	}
	if peer_link_changed do _ = app_sync_tab_titles(app) // "box (lost):" marks follow at once
	if dirty {
		app.layout.top_bar_reveal_timer = 2.0
		app_mark_chrome_dirty(app)
	}
	return
}

// _apply_row keeps a shown session's process facts current and mirrors the
// others (background sessions) into the registry.
@(private)
_apply_row :: proc(app: ^Term_App, row: proto.Session_Row, peer: string) -> bool {
	shown := app_shown_session(app, row.id, peer)
	controlled := false // an automation took or left it: its banner changes
	core_changed := false
	if shown != nil {
		effective_cwd := row.cwd
		if len(effective_cwd) == 0 && shown.info.cwd_len > 0 {
			effective_cwd = string(shown.info.cwd_buf[:shown.info.cwd_len])
		}
		hl.session_set_info(shown, i32(row.pid), 0, row.process, effective_cwd)
		shown.exit = proto.Exit_Msg{code = i32(row.exit_code)} if row.state == .Exit else nil
		hl.session_set_command(shown, row.command)
		core_changed = sess_feat.session_set_core_view(shown, row)
		// Never badge a fresh idle shell as "done" before any command actually ran.
		if _session_in_active_tab(app, shown) || (len(row.command) == 0 && row.state != .Running && shown.core.finish_status == .Ok) {
			shown.core_seen_seq = shown.core.finish_seq
		}
		if peer == "" do app_quit_note_row(app, row) // a peer's session is never ended from here
		controlled = sess_feat.session_set_controller(shown, row.controller, row.controller_pass)
		if app_sync_tab_titles(app) {
			app_mark_chrome_dirty(app)
		}
	}
	// A session attached to ANY live window (this one or another) is not a background session,
	// unless this window is currently peeking at it.
	in_tab := (shown != nil || row.attached) && !app_peek_shows(app, row.id, peer)
	return sess_feat.session_registry_apply_row(&app.session_reg, row, peer, in_tab) || controlled || core_changed
}

@(private = "file")
_session_in_active_tab :: proc(app: ^Term_App, sess: ^sess_feat.Terminal_Session) -> bool {
	if app == nil || sess == nil do return false
	_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if active_tab == nil do return false
	for &p in app.mux.panes do if p.session == sess && mux_feat.pane_is_popup_session(&p) do return p.popup.tab_id == active_tab.id && !p.is_minimized
	pane_ids := make([dynamic]u32, context.temp_allocator)
	app_tab_pane_ids(active_tab, &pane_ids)
	for pid in pane_ids {
		if p := mux_feat.multiplexer_get_pane(&app.mux, pid); p != nil && p.session == sess {
			return true
		}
	}
	return false
}

// app_shown_session is the pane session of this viewer showing session id of
// peer's core ("" = this machine's): ids are only unique per core.
app_shown_session :: proc(app: ^Term_App, id: u32, peer := "") -> ^sess_feat.Terminal_Session {
	for &p in app.mux.panes {
		if p.session == nil do continue
		sid, from := client_feat.client_set_session(&app.clients, p.session)
		if sid == id && from == peer do return p.session
	}
	return nil
}

// app_detach_focused_pane sends the focused pane's session to the background.
// The last pane of the last tab is replaced by a fresh shell (detach never quits).
app_detach_focused_pane :: proc(app: ^Term_App) -> bool {
	if app == nil do return false
	pane_id := app.mux.focused_pane_id
	p := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	if p == nil || p.session == nil do return false
	tab_idx := app_tab_of_pane(app, pane_id)
	if tab_idx < 0 do return false
	if mux_feat.pane_is_popup_session(p) {
		app_close_popup_session(app, pane_id, false)
		return true
	}
	sess_feat.session_provider_release(&app.mux.provider, p.session, false)
	p.session = nil
	terminal_view_release_pane(&app.term_view, pane_id)
	tab := &app.tabs_mgr.entries[tab_idx]
	if tab.split_tree != nil do _ = chrome_splits.split_tree_remove_pane(&tab.split_tree, pane_id, app.tabs_mgr.allocator)
	mux_feat.multiplexer_close_pane(&app.mux, pane_id, false)
	switch {
	case tab.split_tree != nil:
		if leaf := chrome_splits.split_tree_first_leaf(tab.split_tree); leaf != nil {
			tab.active_pane_id = leaf.pane_id
			mux_feat.multiplexer_focus_pane(&app.mux, tab.active_pane_id)
		}
	case len(app.tabs_mgr.entries) > 1:
		app_drop_tab_popups(app, tab.id, false) // nobody asked to end them
		app_close_tab(app, tab_idx)
	case:
		_ = app_spawn_default_tab(app)
	}
	app_sync_layout_and_winsize(app)
	for &pane in app.mux.panes {
		if pane.kind == .Terminal && pane.session != nil && pane.rect[2] > 0 do damage.damage_mark_all(&pane.session.term.damage)
	}
	app_mark_chrome_dirty(app)
	return true
}

// app_tab_of_pane: the index of the tab holding pane_id (-1: none).
app_tab_of_pane :: proc(app: ^Term_App, pane_id: u32) -> int {
	if p := mux_feat.multiplexer_get_pane(&app.mux, pane_id); mux_feat.pane_is_popup_session(p) {
		return tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, p.popup.tab_id)
	}
	for &tab, i in app.tabs_mgr.entries {
		if tab.active_pane_id == pane_id || chrome_splits.split_tree_find_leaf(tab.split_tree, pane_id) != nil do return i
	}
	return -1
}

// app_attach_registered_session attaches background session id of peer ("" =
// this machine) through that peer's client, sized for a pane filling area
// (physical pixels). The caller shows it. nil: it ended or cannot be reached.
app_attach_registered_session :: proc(app: ^Term_App, id: u32, peer: string, area: [4]f32) -> ^sess_feat.Terminal_Session {
	entry := sess_feat.session_registry_find(&app.session_reg, id, peer)
	if entry == nil || entry.state == .Exit do return nil
	c := &app.clients.local
	if peer != "" {
		// Listed only while its client is open; nil = lost since.
		if c = client_feat.client_set_open_peer(&app.clients, peer); c == nil do return nil
	}
	cols := max(20, int((area[2] - 2.0 * app.layout.metrics.pane_pad_x) / app.layout.metrics.cell_w))
	rows := max(10, int((area[3] - 2.0 * app.layout.metrics.pane_pad_y) / app.layout.metrics.cell_h))
	size := proto.Size_Msg{
		cols = u16(cols), rows = u16(rows),
		xpixel = u16(f32(cols) * app.layout.metrics.cell_w), ypixel = u16(f32(rows) * app.layout.metrics.cell_h),
	}
	sess := client_feat.client_attach(c, {id = id, size = size})
	if sess != nil do hl.model_set_clipboard_sink(sess, _app_osc_52_sink, rawptr(&app.clipboard))
	return sess
}

// app_attach_background_session shows background session id of peer ("" =
// this machine) in a new tab.
app_attach_background_session :: proc(app: ^Term_App, id: u32, peer: string) -> bool {
	if app == nil do return false
	sess := app_attach_registered_session(app, id, peer, layout_compute_content_area(&app.layout))
	if sess == nil do return false
	title: string
	if entry := sess_feat.session_registry_find(&app.session_reg, id, peer); entry != nil do title = sess_feat.registry_text(&entry.title)
	pane_id := mux_feat.multiplexer_add_terminal_pane(&app.mux, sess)
	_, new_tab_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, title if len(title) > 0 else "Restored", pane_id)
	_ = sess_feat.session_registry_remove(&app.session_reg, id, peer)
	if new_tab_idx >= 0 do app_select_tab(app, new_tab_idx)
	damage.damage_mark_all(&sess.term.damage)
	app_mark_chrome_dirty(app)
	return true
}
