package feature_session_core_tests

// Which 7501 steps earn a --notify line, without PTY timing.

import "core:testing"
import core ".."
import proto "../../../../packages/session_wire"
@(test)
test_notify_state_idle_only_after_a_report :: proc(t: ^testing.T) {
	to_idle := core.State_Step{prev_state = .Running, state = .Idle}
	testing.expect_value(t, core.sm_notify_state(.Osc7501, to_idle), proto.Session_State.Idle)
	testing.expect_value(t, core.sm_notify_state(.Pgrp, to_idle), proto.Session_State.Prompt)
}

@(test)
test_notify_state_blocked_once_per_change :: proc(t: ^testing.T) {
	to_blocked := core.State_Step{prev_state = .Running, state = .Blocked}
	testing.expect_value(t, core.sm_notify_state(.Pgrp, to_blocked), proto.Session_State.Blocked)
	still := core.State_Step{prev_state = .Blocked, state = .Blocked}
	testing.expect_value(t, core.sm_notify_state(.Osc7501, still), proto.Session_State.Prompt)
	working := core.State_Step{prev_state = .Idle, state = .Running}
	testing.expect_value(t, core.sm_notify_state(.Osc7501, working), proto.Session_State.Prompt)
}
