package term

import "core:testing"
import comp "../../../packages/ui/components"
import extension "../../../packages/vt/extension"

@test
test_app_tab_progress_state_mapping :: proc(t: ^testing.T) {
	testing.expect_value(t, app_tab_progress_state(extension.Progress_State.None),          comp.Tab_Progress_State.None)
	testing.expect_value(t, app_tab_progress_state(extension.Progress_State.Normal),        comp.Tab_Progress_State.Normal)
	testing.expect_value(t, app_tab_progress_state(extension.Progress_State.Error),         comp.Tab_Progress_State.Error)
	testing.expect_value(t, app_tab_progress_state(extension.Progress_State.Indeterminate), comp.Tab_Progress_State.Indeterminate)
	testing.expect_value(t, app_tab_progress_state(extension.Progress_State.Paused),        comp.Tab_Progress_State.Paused)
}
