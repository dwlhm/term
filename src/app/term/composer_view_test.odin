package term

import "core:testing"
import pipeline "../../../packages/composer/pipeline"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

@test
test_app_wants_popup_layer_requires_live_floating_terminal :: proc(t: ^testing.T) {
	mux: mux_feat.Multiplexer
	defer delete(mux.panes)
	testing.expect(t, !_app_wants_popup_layer(&mux), "Empty multiplexer must not need a popup layer")

	sess: sess_feat.Terminal_Session
	append(&mux.panes, mux_feat.Pane_Entry{
		kind    = .Terminal,
		session = &sess,
	})
	testing.expect(t, !_app_wants_popup_layer(&mux), "Tiled terminal must not need a popup layer")

	mux.panes[0].is_floating = true
	testing.expect(t, _app_wants_popup_layer(&mux), "Floating terminal with a session needs a popup layer")

	mux.panes[0].session = nil
	testing.expect(t, !_app_wants_popup_layer(&mux), "Floating pane without a session must not need a popup layer")
}

// A see-through window whose clear color kept its full rgb lit up wherever a faint shadow
// was drawn over it: the shadow's outer edge showed as a light ring.
@test
test_composer_view_clear_color_is_premultiplied :: proc(t: ^testing.T) {
	Case :: struct { color, want: [4]f64 }
	cases := [?]Case{
		{{0.5, 0.25, 0.125, 0.0}, {0, 0, 0, 0}},
		{{0.5, 0.25, 0.125, 0.5}, {0.25, 0.125, 0.0625, 0.5}},
		{{0.5, 0.25, 0.125, 1.0}, {0.5, 0.25, 0.125, 1.0}},
	}
	cv: Composer_View
	for c in cases {
		composer_view_set_clear_color(&cv, c.color)
		testing.expect_value(t, cv.pipe.clear_color, c.want)
	}
	composer_view_set_clear_color(nil, {1, 1, 1, 1})
}

@test
test_composer_view_sync_popup_absent_release_is_noop :: proc(t: ^testing.T) {
	cv: Composer_View
	composer_view_sync_popup(&cv, false)
	testing.expect(t, pipeline.composer_pipeline_get_layer(&cv.pipe, POPUP_LAYER_ID) == nil)
}
