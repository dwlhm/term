package term

import "core:testing"

// The pointer leaving the window over a tab (out through the top edge) must
// clear the tab hover: otherwise the tab's path tooltip stays on screen.
@(test)
test_mouse_leave_clears_tab_hover :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	app.layout.tab_bar_hover = {kind = .Tab, tab_idx = 0}
	app.layout.tab_bar_hovered = true

	testing.expect(t, app_handle_mouse_leave(app), "a hovered tab bar changes on leave")
	testing.expect_value(t, app.layout.tab_bar_hover.kind, Tab_Bar_Hover_Kind.None)
	testing.expect_value(t, app.layout.tab_bar_hover.tab_idx, -1)
	testing.expect(t, !app.layout.tab_bar_hovered, "the bar is no longer hovered")
	testing.expect(t, !app_handle_mouse_leave(app), "a second leave changes nothing")
}
