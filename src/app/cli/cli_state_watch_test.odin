package cli

// A wait that Blocked or Idle would end uses the core's own state watch
// (WATCH Blocked / Idle, link 0.18.0), so a state that lasts only inside one
// chunk of output is not missed between snapshots; other conditions keep the
// settle loop.

import "core:testing"
import proto "../../../packages/session_wire"

@(private = "file")
_opts :: proc(conds: ..string) -> (opts: Cli_Wait_Options) {
	for raw in conds {
		cond, _, ok := app_parse_until_cond(raw)
		assert(ok, raw)
		opts.conds[opts.cond_count] = cond
		opts.cond_count += 1
	}
	return
}

@(private = "file")
_while :: proc(state: string) -> (opts: Cli_Wait_Options) {
	cond, _, ok := app_parse_while_cond(state)
	assert(ok, state)
	opts.conds[0], opts.cond_count = cond, 1
	return
}

@(test)
test_until_blocked_or_idle_watches_the_state :: proc(t: ^testing.T) {
	testing.expect_value(t, _state_watch_events(_opts("blocked"), .Running), proto.Watch_Event_Flags{.Blocked, .Exit})
	testing.expect_value(t, _state_watch_events(_opts("idle", "prompt"), .Running), proto.Watch_Event_Flags{.Idle, .Exit})
	testing.expect_value(t, _state_watch_events(_opts("blocked", "idle"), .Running), proto.Watch_Event_Flags{.Blocked, .Idle, .Exit})
	testing.expect_value(t, _state_watch_events(_opts("prompt", "running"), .Running), proto.Watch_Event_Flags{})
}

@(test)
test_while_watches_the_states_that_would_end_it :: proc(t: ^testing.T) {
	testing.expect_value(t, _state_watch_events(_while("running"), .Running), proto.Watch_Event_Flags{.Blocked, .Idle, .Exit})
	testing.expect_value(t, _state_watch_events(_while("blocked"), .Blocked), proto.Watch_Event_Flags{.Idle, .Exit})
}

// The core answers a watch for the present state at once: asking for it
// after a mark would spin.
@(test)
test_the_present_state_is_not_watched :: proc(t: ^testing.T) {
	testing.expect_value(t, _state_watch_events(_while("running"), .Idle), proto.Watch_Event_Flags{.Blocked, .Exit})
	testing.expect_value(t, _state_watch_events(_while("running"), .Blocked), proto.Watch_Event_Flags{.Idle, .Exit})
	testing.expect_value(t, _state_watch_events(_opts("idle"), .Idle), proto.Watch_Event_Flags{})
}
