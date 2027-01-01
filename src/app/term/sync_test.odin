package term

import "core:testing"
import "core:time"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

@(test)
test_deferred_redraw_survives_idle_tick :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	sess := new(sess_feat.Terminal_Session)
	defer free(sess)
	append(&app.mux.panes, mux_feat.Pane_Entry{kind = .Terminal, session = sess})
	defer delete(app.mux.panes)
	now := time.now()
	app.window_visible = true
	sess.term.parser.sync_output = true
	_, held := app_frame_ready(app, now, {term = true}, false)
	testing.expect(t, !held)
	_, early := app_frame_ready(app, now, {chrome = true}, false)
	testing.expect(t, !early)
	later := time.time_add(now, time.Duration(SYNC_OUTPUT_HOLD_MS + 1) * time.Millisecond)
	dirty, ready := app_frame_ready(app, later, {}, false)
	testing.expect(t, ready && dirty.term && dirty.chrome, "timeout must draw both layers without new input")
	_, again := app_frame_ready(app, later, {}, false)
	testing.expect(t, !again)

	sess.term.parser.sync_output = false
	app.window_visible = false
	_, hidden := app_frame_ready(app, later, {term = true}, false)
	testing.expect(t, !hidden)
	app.window_visible = true
	restored, visible := app_frame_ready(app, later, {}, false)
	testing.expect(t, visible && restored.term && !restored.chrome, "restore must repaint pending content")
}
