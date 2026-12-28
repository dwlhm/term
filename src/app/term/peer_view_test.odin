package term

import "core:strings"
import "core:testing"
import "core:time"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"

@(test)
test_custom_title_peer_tab_keeps_peer_mark :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app := new(Term_App)
	defer free(app)
	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	defer tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	mux_feat.multiplexer_init(&app.mux, {})
	defer mux_feat.multiplexer_destroy(&app.mux, false)
	layout_init(&app.layout, 1200, 800, 1.0)
	app.layout.top_bar_anim_t = 1.0

	peer_client := new(client_feat.Peer_Client)
	defer free(peer_client)
	peer_client.c.peer_len = copy(peer_client.c.peer_buf[:], "box")
	app.clients.peers[0] = peer_client

	peer_sess := new(sess_feat.Terminal_Session)
	defer free(peer_sess)
	peer_client.c.links[0] = {state = .Attached, id = 7, sess = peer_sess}

	local_sess := new(sess_feat.Terminal_Session)
	defer free(local_sess)
	app.clients.local.links[0] = {state = .Attached, id = 3, sess = local_sess}

	peer_pane := mux_feat.multiplexer_add_terminal_pane(&app.mux, peer_sess)
	local_pane := mux_feat.multiplexer_add_terminal_pane(&app.mux, local_sess)
	_, peer_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "box: zsh", peer_pane)
	_, local_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "zsh", local_pane)

	// Rename the peer tab to a custom title: entry.title_buf keeps "My Build"
	// for CLI tab lookup, while every user-facing display keeps the peer mark.
	testing.expect(t, tabs_feat.tabs_manager_set_custom_title(&app.tabs_mgr, peer_idx, "My Build"))
	testing.expect(t, tabs_feat.tabs_manager_set_custom_title(&app.tabs_mgr, local_idx, "My Local"))
	testing.expect_value(t, string(app.tabs_mgr.entries[peer_idx].title_buf[:app.tabs_mgr.entries[peer_idx].title_len]), "My Build")
	testing.expect_value(t, tab_peer_display_title(&app.tabs_mgr, &app.mux, &app.clients, peer_idx), "box: My Build")
	testing.expect_value(t, tab_peer_display_title(&app.tabs_mgr, &app.mux, &app.clients, local_idx), "My Local")

	// Identity pill shows the peer mark on the custom-titled peer tab.
	tabs_feat.tabs_manager_select_tab(&app.tabs_mgr, peer_idx)
	pill_props, pill_ok := identity_pill_view_props(&app.layout, &app.tabs_mgr, 1.0, .None, true, &app.mux, &app.clients)
	testing.expect(t, pill_ok)
	testing.expect_value(t, pill_props.title, "box: My Build")

	// view ls also shows the peer mark on the custom-titled peer tab.
	view_tabs := control_view_tabs(app)
	testing.expect_value(t, view_tabs[peer_idx].title, "box: My Build")
	testing.expect_value(t, view_tabs[local_idx].title, "My Local")

	// When the peer link drops, the custom-titled tab immediately shows "(lost)".
	peer_client.lost = true
	testing.expect_value(t, tab_peer_display_title(&app.tabs_mgr, &app.mux, &app.clients, peer_idx), "box (lost): My Build")
	pill_lost, _ := identity_pill_view_props(&app.layout, &app.tabs_mgr, 1.0, .None, true, &app.mux, &app.clients)
	testing.expect_value(t, pill_lost.title, "box (lost): My Build")
	view_tabs_lost := control_view_tabs(app)
	testing.expect_value(t, view_tabs_lost[peer_idx].title, "box (lost): My Build")
}

@(test)
test_attach_fallback_sets_in_window_notice :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app := new(Term_App)
	defer free(app)
	app.start_time = time.now()

	app_note_attach_fallback(app, 1, 42, "box")
	testing.expect_value(t, app.gui.notice.tab_id, u32(1))
	title := string(app.gui.notice.title_buf[:app.gui.notice.title_len])
	body := string(app.gui.notice.body_buf[:app.gui.notice.body_len])
	testing.expect(t, strings.contains(title, "box"), "peer fallback toast names the peer")
	testing.expect(t, strings.contains(body, "42") && strings.contains(body, "local shell"), "peer fallback toast explains session & fallback")

	app_note_attach_fallback(app, 2, 9, "")
	testing.expect_value(t, app.gui.notice.tab_id, u32(2))
	local_title := string(app.gui.notice.title_buf[:app.gui.notice.title_len])
	testing.expect(t, strings.contains(local_title, "9"), "local fallback toast names the session")
}
