package feature_multiplexer_tests

import "core:testing"
import feature ".."
import session "../../session"


// test_provider gives panes Terminal-only sessions: no program behind them.
test_provider :: proc() -> session.Session_Provider {
	return {spawn = proc(user: rawptr, config: session.Session_Config) -> ^session.Terminal_Session {
		return session.session_create(session.session_config_size(config), 0, {})
	}}
}

@test
test_multiplexer_lifecycle :: proc(t: ^testing.T) {
	m: feature.Multiplexer
	feature.multiplexer_init(&m, test_provider())
	defer feature.multiplexer_destroy(&m, true)

	cfg := session.Session_Config{
		shell = "/bin/sh",
		rows  = 24,
		cols  = 80,
	}

	// 1. Create Terminal pane
	id1 := feature.multiplexer_create_terminal_pane(&m, cfg)
	testing.expect(t, id1 != 0, "Create terminal pane 1 failed")
	testing.expect_value(t, id1, u32(1))
	testing.expect_value(t, m.focused_pane_id, u32(1))

	p1 := feature.multiplexer_get_pane(&m, id1)
	testing.expect(t, p1 != nil, "Pane 1 not found")
	testing.expect_value(t, p1.kind, feature.Pane_Kind.Terminal)

	// 2. Create second Terminal pane
	id2 := feature.multiplexer_create_terminal_pane(&m, cfg)
	testing.expect_value(t, id2, u32(2))

	p2 := feature.multiplexer_get_pane(&m, id2)
	testing.expect(t, p2 != nil, "Pane 2 not found")
	testing.expect_value(t, p2.kind, feature.Pane_Kind.Terminal)
	testing.expect(t, p2.session != nil, "Terminal pane should have session")

	// 3. Focus cycling
	next_f := feature.multiplexer_cycle_focus(&m, forward = true)
	testing.expect_value(t, next_f, u32(2))
	testing.expect_value(t, m.focused_pane_id, u32(2))

	next_b := feature.multiplexer_cycle_focus(&m, forward = false)
	testing.expect_value(t, next_b, u32(1))
	testing.expect_value(t, m.focused_pane_id, u32(1))

	// 4. Zoom toggle
	zoomed := feature.multiplexer_toggle_zoom(&m, id1)
	testing.expect(t, zoomed, "Zoom should be active")
	testing.expect_value(t, m.zoomed_pane_id, id1)

	unzoomed := feature.multiplexer_toggle_zoom(&m, id1)
	testing.expect(t, !unzoomed, "Zoom should be deactivated")
	testing.expect_value(t, m.zoomed_pane_id, u32(0))

	// 5. Close pane
	ok_close := feature.multiplexer_close_pane(&m, id1, true)
	testing.expect(t, ok_close, "Close pane 1 failed")
	testing.expect_value(t, len(m.panes), 1)
	testing.expect_value(t, m.focused_pane_id, id2)
}

@(private = "file")
Released :: struct { count: int, kill: bool }

// The caller of close decides whether the program ends (close-guard IM-1):
// a pane closed with kill = false hands its session back to stay running.
@test
test_close_pane_passes_the_callers_kill :: proc(t: ^testing.T) {
	got: Released
	p := test_provider()
	p.user = &got
	p.release = proc(user: rawptr, sess: ^session.Terminal_Session, kill: bool) {
		r := (^Released)(user)
		r.count, r.kill = r.count + 1, kill
		session.session_destroy(sess)
	}
	m: feature.Multiplexer
	feature.multiplexer_init(&m, p)
	defer feature.multiplexer_destroy(&m, true)
	cfg := session.Session_Config{shell = "/bin/sh", rows = 24, cols = 80}

	id := feature.multiplexer_create_terminal_pane(&m, cfg)
	testing.expect(t, feature.multiplexer_close_pane(&m, id, false))
	testing.expect_value(t, got, Released{count = 1, kill = false})
	id = feature.multiplexer_create_terminal_pane(&m, cfg)
	testing.expect(t, feature.multiplexer_close_pane(&m, id, true))
	testing.expect_value(t, got, Released{count = 2, kill = true})
}
