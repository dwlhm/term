package term

import "core:testing"

import core_terminal "../../../packages/vt"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

@test
test_close_focused_layer_restores_root_test :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	tabs_feat.tabs_manager_init(&app.tabs_mgr, {0, 0, 800, 40})
	defer tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "zsh", 1)
	_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	leaf := active_tab.split_tree
	testing.expect(t, leaf != nil, "the new tab has a split tree")
	leaf.pane_id = 1

	sess := sess_feat.session_create({cols = 80, rows = 24}, 1, {})
	defer sess_feat.session_destroy(sess)
	append(&sess.term.surfaces, core_terminal.Terminal_Surface{
		id = 5, visible = true, kind = .Split, image_id = 7,
	})
	append(&app.mux.panes, mux_feat.Pane_Entry{id = 1, session = sess, is_focused = true})
	append(&app.mux.panes, mux_feat.Pane_Entry{id = 2, session = sess, surface_id = 5})
	defer delete(app.mux.panes)

	sess.term.focused_surface_id = 5
	sess.term.focus_requested = false
	testing.expect(t, core_terminal.terminal_surface_close(&sess.term, 5), "focused surface closes")
	testing.expect(t, sess.term.focused_surface_id == 0 && sess.term.focus_requested, "close requests focus restoration")

	_ = surface_sync_split_tree(app)
	testing.expect(t, app.mux.panes[0].is_focused, "root pane regains focus")
	testing.expect(t, active_tab.active_pane_id == 1, "active pane is the root after close")
}
