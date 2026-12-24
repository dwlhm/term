package term

// How a peer's session looks in this window: its tab names the peer (PA2:
// text first; the final form follows ui-redesign), and a pane whose peer's
// link is down says so on a banner, since what is typed there is dropped
// (client_reconnect clears the queue) until the link comes back.

import "core:fmt"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"

// Peer_Lost_Pane: a pane session whose peer's client is lost.
Peer_Lost_Pane :: struct {
	session: ^sess_feat.Terminal_Session,
	peer:    string,
}

// app_peer_title: title marked with the peer pane_id's session lives on
// ("box: title", "box (lost): title"); title itself for this machine's.
app_peer_title :: proc(app: ^Term_App, pane_id: u32, title: string) -> string {
	p := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	if p == nil || p.session == nil do return title
	_, peer := client_feat.client_set_session(&app.clients, p.session)
	if peer == "" do return title
	if client_feat.client_set_lost(&app.clients, p.session) do return fmt.tprintf("%s (lost): %s", peer, title)
	return fmt.tprintf("%s: %s", peer, title)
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
	p := mux_feat.multiplexer_get_pane(&app.mux, app.tabs_mgr.entries[tab_idx].active_pane_id)
	return p != nil && client_feat.client_set_lost(&app.clients, p.session)
}

// peer_lost_banner_props: the banner of pane when its session is in lost
// (false = its peer's link is up, or it is this machine's).
peer_lost_banner_props :: proc(layout: ^Layout_State, pane: ^mux_feat.Pane_Entry, lost: []Peer_Lost_Pane) -> (props: comp.Notice_Banner_Props, ok: bool) {
	if layout == nil || pane == nil || pane.session == nil do return {}, false
	for l in lost {
		if l.session != pane.session do continue
		return comp.Notice_Banner_Props{
			pane_box     = ui.box_from_rect(pane.rect),
			text         = fmt.tprintf("No link to peer %s: input here is dropped · reconnecting", l.peer),
			dot_color    = ui.COLOR_CHROME_WARNING,
			highlight_bg = true,
			scale        = layout.metrics.scale,
			alpha        = 1.0,
			measure      = metrics_text_measure(&layout.metrics),
		}, true
	}
	return {}, false
}
