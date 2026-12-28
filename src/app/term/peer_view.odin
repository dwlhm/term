package term

// How a peer's session looks in this window: its tab names the peer (PA2:
// text first; the final form follows ui-redesign), and a pane whose peer's
// link is down says so on a banner, since what is typed there is dropped
// (client_reconnect clears the queue) until the link comes back.

import "core:fmt"
import "core:time"
import chrome_splits "../../../packages/splits"
import gui_widgets "../../../packages/gui/widgets"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"

// Peer_Lost_Pane: a pane session whose peer's client is lost.
Peer_Lost_Pane :: struct {
	session: ^sess_feat.Terminal_Session,
	peer:    string,
}

// peer_title_for: title marked with the peer pane_id's session lives on
// ("box: title", "box (lost): title"); title itself for this machine's.
peer_title_for :: proc(mux: ^mux_feat.Multiplexer, clients: ^client_feat.Client_Set, pane_id: u32, title: string) -> string {
	if mux == nil || clients == nil do return title
	p := mux_feat.multiplexer_get_pane(mux, pane_id)
	if p == nil || p.session == nil do return title
	_, peer := client_feat.client_set_session(clients, p.session)
	if peer == "" do return title
	if client_feat.client_set_lost(clients, p.session) do return fmt.tprintf("%s (lost): %s", peer, title)
	return fmt.tprintf("%s: %s", peer, title)
}

// app_peer_title: title marked with the peer pane_id's session lives on
// ("box: title", "box (lost): title"); title itself for this machine's.
app_peer_title :: proc(app: ^Term_App, pane_id: u32, title: string) -> string {
	if app == nil do return title
	return peer_title_for(&app.mux, &app.clients, pane_id, title)
}

// tab_peer_display_title: the display title for tab_idx, preserving its peer
// mark ("box: …" / "box (lost): …") even when the tab has a custom title
// (entry.title_buf keeps the plain custom title so CLI tab lookup still matches).
tab_peer_display_title :: proc(tabs: ^tabs_feat.Tabs_Manager, mux: ^mux_feat.Multiplexer, clients: ^client_feat.Client_Set, tab_idx: int) -> string {
	if tabs == nil || tab_idx < 0 || tab_idx >= len(tabs.entries) do return tabs_feat.TAB_TITLE_FALLBACK
	base := tabs_feat.tabs_manager_display_title(tabs, tab_idx)
	entry := &tabs.entries[tab_idx]
	if !entry.custom_title || mux == nil || clients == nil do return base
	pane_id := entry.active_pane_id
	if entry.split_tree != nil {
		if leaf := chrome_splits.split_tree_first_leaf(entry.split_tree); leaf != nil do pane_id = leaf.pane_id
	}
	return peer_title_for(mux, clients, pane_id, base)
}

// app_note_attach_fallback shows an in-window toast when a torn-off window
// could not attach its target session (e.g. peer bridge dropped during the
// hand-off) and fell back to opening a local shell.
app_note_attach_fallback :: proc(app: ^Term_App, tab_id, session_id: u32, peer: string) {
	if app == nil || tab_id == 0 do return
	now := time.since(app.start_time)
	if peer != "" {
		tab_notice_set(
			&app.gui.notice,
			tab_id,
			fmt.tprintf("Peer %s unreachable", peer),
			fmt.tprintf("Could not attach session %d on %s; opened a local shell", session_id, peer),
			now,
		)
	} else {
		tab_notice_set(
			&app.gui.notice,
			tab_id,
			fmt.tprintf("Session %d unavailable", session_id),
			"Could not attach session in new window; opened a local shell",
			now,
		)
	}
	app_mark_chrome_dirty(app)
}

// app_peer_lost_panes: the panes whose peer's link is down (temp).
app_peer_lost_panes :: proc(app: ^Term_App) -> []Peer_Lost_Pane {
	any_lost := false // each frame: no pane walk while every link is up
	for p in app.clients.peers do any_lost ||= p != nil && p.lost
	if !any_lost do return nil
	lost := make([dynamic]Peer_Lost_Pane, context.temp_allocator)
	for &p in app.mux.panes {
		if p.session == nil || !client_feat.client_set_lost(&app.clients, p.session) do continue
		_, peer := client_feat.client_set_session(&app.clients, p.session)
		append(&lost, Peer_Lost_Pane{p.session, peer})
	}
	return lost[:]
}

// app_tab_hand_off_blocked: tab_idx shows a session of a peer whose link is
// down, so a new window could not attach it; the tab stays here instead of
// being let go of (app_hand_off_tab_session).
app_tab_hand_off_blocked :: proc(app: ^Term_App, tab_idx: int) -> bool {
	if tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) do return false
	p := mux_feat.multiplexer_get_pane(&app.mux, app_tab_tiled_pane(app, &app.tabs_mgr.entries[tab_idx]))
	return p != nil && client_feat.client_set_lost(&app.clients, p.session)
}

// peer_lost_banner_props: the banner of pane when its session is in lost
// (false = its peer's link is up, or it is this machine's).
peer_lost_banner_props :: proc(pane: ^mux_feat.Pane_Entry, lost: []Peer_Lost_Pane, density: f32, text_buf: ^[192]u8) -> (props: gui_widgets.Banner_Props, ok: bool) {
	if pane == nil || pane.session == nil || text_buf == nil do return {}, false
	inv := 1.0 / max(f32(1.0), density)
	p := term_palette()
	for l in lost {
		if l.session != pane.session do continue
		return gui_widgets.Banner_Props{
			bounds    = {pane.rect[0] * inv, pane.rect[1] * inv, pane.rect[2] * inv, pane.rect[3] * inv},
			text      = fmt.bprintf(text_buf[:], "No link to peer %s: input here is dropped · reconnecting", l.peer),
			dot_color = term_color(p.warning),
			highlight = true,
			opacity   = 1.0,
			theme     = term_banner_theme(p),
		}, true
	}
	return {}, false
}
