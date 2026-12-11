package headless_tests

// Which 7501 steps earn a --notify line, without PTY timing.

import "core:testing"
import hl ".."
@(test)
test_notify_state_idle_only_after_a_report :: proc(t: ^testing.T) {
	to_idle := hl.State_Step{prev_state = .Running, state = .Idle}
	testing.expect_value(t, hl.sm_notify_state(.Osc7501, to_idle), hl.Session_State.Idle)
	testing.expect_value(t, hl.sm_notify_state(.Pgrp, to_idle), hl.Session_State.Prompt)
}

@(test)
test_notify_state_blocked_once_per_change :: proc(t: ^testing.T) {
	to_blocked := hl.State_Step{prev_state = .Running, state = .Blocked}
	testing.expect_value(t, hl.sm_notify_state(.Pgrp, to_blocked), hl.Session_State.Blocked)
	still := hl.State_Step{prev_state = .Blocked, state = .Blocked}
	testing.expect_value(t, hl.sm_notify_state(.Osc7501, still), hl.Session_State.Prompt)
	working := hl.State_Step{prev_state = .Idle, state = .Running}
	testing.expect_value(t, hl.sm_notify_state(.Osc7501, working), hl.Session_State.Prompt)
}
