package term

import "core:testing"
import comp "../../../packages/ui/components"

// The pointer leaving the window over the identity pill (out through the top
// edge) must clear the hover: no motion event follows, so it would stay lit.
@(test)
test_mouse_leave_clears_top_bar_hover :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	app.layout.top_bar_hover = .Group
	app.layout.tab_bar_hovered = true

	testing.expect(t, app_handle_mouse_leave(app), "a hovered top bar changes on leave")
	testing.expect_value(t, app.layout.top_bar_hover, comp.Identity_Pill_Part.None)
	testing.expect(t, !app.layout.tab_bar_hovered, "the bar is no longer hovered")
	testing.expect(t, !app_handle_mouse_leave(app), "a second leave changes nothing")
}
