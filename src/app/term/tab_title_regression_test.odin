package term

import "core:testing"
import ss "../../../packages/state_sync"
import wire "../../../packages/state_sync/wire"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

// Bug A-16: OSC 0/2 titles arriving via State Sync (frames from core) must reach
// the tab title in the GUI viewer.
@test
test_a16_osc2_title_via_state_sync_reaches_tab :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	tabs_feat.tabs_manager_init(&app.tabs_mgr, {0, 0, 800, 30})
	defer tabs_feat.tabs_manager_destroy(&app.tabs_mgr)

	sess := sess_feat.session_create({cols = 80, rows = 24}, {})
	defer sess_feat.session_destroy(sess)
	sess_feat.session_enable_sync(sess)

	append(&app.mux.panes, mux_feat.Pane_Entry{id = 1, kind = .Terminal, session = sess})
	defer delete(app.mux.panes)
	tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "Initial", 1)

	frame := ss.Frame{
		epoch = 1,
		seq = 1,
		events = []ss.Event{
			ss.Title_Event{text = "Spek term/ui-comfort"},
		},
	}
	encoded := make([dynamic]u8, context.temp_allocator)
	at := wire.begin_message(&encoded)
	wire.encode_frame(&frame, &encoded)
	wire.end_message(&encoded, at)

	// Feed frame through session inbox as GUI's link IO thread does
	ok_push := sess_feat.session_inbox_push(sess, encoded[:])
	testing.expect(t, ok_push, "frame must be pushed into session inbox")

	// Drain session inbox (calls _sync_feed and cells_apply)
	_, _ = sess_feat.session_drain(sess)

	// Sync tab titles
	app_sync_tab_titles(app)

	tab_title := string(app.tabs_mgr.entries[0].title_buf[:app.tabs_mgr.entries[0].title_len])
	testing.expect_value(t, tab_title, "Spek term/ui-comfort")
}
