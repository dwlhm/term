package cli

// `read --until blocked|idle` waits on the core's own state watch (WATCH
// Blocked / Idle, link 0.18.0), so a state that lasts only inside one chunk
// of output is not missed between snapshots; other conditions keep the
// settle loop.

import "core:testing"
import proto "../../../packages/session_wire"

@(private = "file")
_opts :: proc(conds: ..string) -> (opts: Cli_Read_Options) {
	for raw in conds {
		cond, _, ok := app_parse_until_cond(raw)
		assert(ok, raw)
		opts.untils[opts.until_count] = cond
		opts.until_count += 1
	}
	return
}

@(test)
test_until_blocked_or_idle_watches_the_state :: proc(t: ^testing.T) {
	testing.expect_value(t, _state_watch_events(_opts("blocked")), proto.Watch_Event_Flags{.Blocked, .Exit})
	testing.expect_value(t, _state_watch_events(_opts("idle", "prompt")), proto.Watch_Event_Flags{.Idle, .Exit})
	testing.expect_value(t, _state_watch_events(_opts("blocked", "idle")), proto.Watch_Event_Flags{.Blocked, .Idle, .Exit})
	testing.expect_value(t, _state_watch_events(_opts("prompt", "running")), proto.Watch_Event_Flags{})
}
