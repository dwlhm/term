package term

// The copy items of the tab and pane context menus: which session they name and what lands on
// the clipboard.

import "core:testing"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"

@(private = "file")
Copied :: struct {
	buf: [128]u8,
	len: int,
}

@(private = "file")
_copied :: proc(c: ^Copied) -> string {return string(c.buf[:c.len])}

@(private = "file")
_bind_clipboard :: proc(app: ^Term_App, out: ^Copied) {
	app.clipboard.user_data = out
	app.clipboard.set_text = proc(text: string, user_data: rawptr) -> bool {
		c := (^Copied)(user_data)
		c.len = copy(c.buf[:], text)
		return true
	}
}

@(test)
test_session_ref_copies_local_and_peer_sessions :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app := new(Term_App)
	defer free(app)
	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	defer tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	mux_feat.multiplexer_init(&app.mux, {})
	defer mux_feat.multiplexer_destroy(&app.mux, false)
	copied: Copied
	_bind_clipboard(app, &copied)

	peer_client := new(client_feat.Peer_Client)
	defer free(peer_client)
	peer_client.c.peer_len = copy(peer_client.c.peer_buf[:], "box")
	app.clients.peers[0] = peer_client
	peer_sess := new(sess_feat.Terminal_Session)
	defer free(peer_sess)
	peer_client.c.links[0] = {state = .Attached, id = 7, sess = peer_sess}
	local_sess := new(sess_feat.Terminal_Session)
	defer free(local_sess)
	app.clients.local.links[0] = {state = .Attached, id = 12, sess = local_sess}

	peer_pane := mux_feat.multiplexer_add_terminal_pane(&app.mux, peer_sess)
	local_pane := mux_feat.multiplexer_add_terminal_pane(&app.mux, local_sess)
	_, peer_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "peer", peer_pane)
	_, local_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "local", local_pane)

	Case :: struct {
		idx:            int,
		want_ref:       Session_Ref,
		want_id_title:  string,
		want_id, want_command: string,
	}
	cases := [?]Case {
		{local_idx, {12, ""}, "Copy Session ID (12)", "12", "termctl 12 read"},
		{peer_idx, {7, "box"}, "Copy Session ID (7)", "7", "termctl --peer box 7 read"},
	}
	for c in cases {
		ref := session_ref_of(&app.clients, tab_session(&app.mux, &app.tabs_mgr.entries[c.idx]))
		testing.expect_value(t, ref, c.want_ref)
		items := session_ref_menu_items(ref)
		testing.expect_value(t, items[0].title, c.want_id_title)
		testing.expect(t, items[0].enabled && items[1].enabled, "both items are live for a session")
		testing.expect(t, app_session_ref_menu_dispatch(app, ref, items[0].action_tag), "copy id is taken")
		testing.expect_value(t, _copied(&copied), c.want_id)
		testing.expect(t, app_session_ref_menu_dispatch(app, ref, items[1].action_tag), "copy command is taken")
		testing.expect_value(t, _copied(&copied), c.want_command)
	}

	// Another item's tag, or a dismissed menu, is left to the menu that was open.
	copied.len = 0
	testing.expect(t, !app_session_ref_menu_dispatch(app, {id = 12}, 1), "another tag is not taken")
	testing.expect(t, !app_session_ref_menu_dispatch(app, {id = 12}, 0), "nor a dismissed menu")
	testing.expect_value(t, copied.len, 0)
}

@(test)
test_session_ref_without_a_session_is_disabled :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	copied: Copied
	_bind_clipboard(app, &copied)
	stray := new(sess_feat.Terminal_Session)
	defer free(stray)

	testing.expect_value(t, session_ref_of(nil, stray), Session_Ref{})
	testing.expect_value(t, session_ref_of(&app.clients, nil), Session_Ref{})
	testing.expect_value(t, session_ref_of(&app.clients, stray), Session_Ref{})
	for item in session_ref_menu_items({}) {
		testing.expect(t, !item.enabled, "no session, nothing to copy")
		testing.expect(t, !app_session_ref_menu_dispatch(app, {}, item.action_tag), "and nothing is copied")
	}
	testing.expect_value(t, copied.len, 0)
}

@(test)
test_session_ref_of_a_peek :: proc(t: ^testing.T) {
	peek := Peek_State{active = true, session_id = 9}
	peek.peer_len = copy(peek.peer_buf[:], "box")
	testing.expect_value(t, peek_session_ref(&peek), Session_Ref{9, "box"})
	peek.active = false
	testing.expect_value(t, peek_session_ref(&peek), Session_Ref{})
}
