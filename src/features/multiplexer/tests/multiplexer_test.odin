package feature_multiplexer_tests

import "core:testing"
import feature ".."
import session "../../session"
import terminal "../../../../packages/vt"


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

@test
test_focus_raises_and_restores_floating_panes :: proc(t: ^testing.T) {
	m: feature.Multiplexer
	feature.multiplexer_init(&m, test_provider())
	defer feature.multiplexer_destroy(&m, true)
	cfg := session.Session_Config{shell = "/bin/sh", rows = 24, cols = 80}
	for _ in 0 ..< 4 do _ = feature.multiplexer_create_terminal_pane(&m, cfg)
	for i in 1 ..= 3 {
		p := &m.panes[i]
		p.is_floating, p.rect, p.z = true, {0, 0, 10, 10}, i
	}
	front :: proc(m: ^feature.Multiplexer) -> u32 {
		out: [8]^feature.Pane_Entry
		n := feature.multiplexer_floating_pane_order(m, out[:])
		return out[n - 1].id
	}

	testing.expect(t, feature.multiplexer_focus_pane(&m, 2))
	testing.expect_value(t, front(&m), u32(2))
	testing.expect_value(t, m.panes[1].z, 4)
	testing.expect(t, feature.multiplexer_focus_pane(&m, 2))
	testing.expect_value(t, m.panes[1].z, 4) // in front already

	testing.expect(t, feature.multiplexer_focus_pane(&m, 1))
	testing.expect_value(t, m.panes[0].z, 0) // tiled
	testing.expect_value(t, front(&m), u32(2))

	// No z above the highest one.
	m.panes[3].z, m.panes[1].z = max(int), max(int)
	testing.expect(t, feature.multiplexer_focus_pane(&m, 3))
	testing.expect_value(t, front(&m), u32(3))

	// Cycling and closing pass minimized panes by; focus itself restores one.
	m.panes[1].is_minimized, m.panes[2].is_minimized = true, true
	testing.expect(t, feature.multiplexer_focus_pane(&m, 1))
	testing.expect_value(t, feature.multiplexer_cycle_focus(&m), u32(4))
	testing.expect_value(t, feature.multiplexer_cycle_focus(&m, forward = false), u32(1))
	testing.expect_value(t, feature.multiplexer_cycle_focus(&m, forward = false), u32(4))
	testing.expect(t, feature.multiplexer_close_pane(&m, 4, true))
	testing.expect_value(t, m.focused_pane_id, u32(1))
	testing.expect(t, m.panes[1].is_minimized && m.panes[2].is_minimized, "still minimized")
	testing.expect(t, feature.multiplexer_focus_pane(&m, 3))
	testing.expect(t, !m.panes[2].is_minimized, "restored")
}

@test
test_a_popup_without_input_never_gets_the_focus :: proc(t: ^testing.T) {
	m: feature.Multiplexer
	feature.multiplexer_init(&m, test_provider())
	defer feature.multiplexer_destroy(&m, true)
	cfg := session.Session_Config{shell = "/bin/sh", rows = 24, cols = 80}
	root := feature.multiplexer_create_terminal_pane(&m, cfg)
	sess := m.panes[0].session
	terminal.terminal_feed_string(&sess.term, "\x1b]8400;3;1;10;3;0;0;0;5;1;0;;1;0\x1b\\\x1b]8400;3;2;10;3;0;0;0;5;1;0\x1b\\")
	mute := feature.multiplexer_add_terminal_pane(&m, sess, 1)
	other := feature.multiplexer_add_terminal_pane(&m, sess, 2)
	for i in 1 ..= 2 do m.panes[i].is_floating, m.panes[i].z = true, i
	m.panes[1].is_minimized = true

	testing.expect(t, !feature.multiplexer_focus_pane(&m, mute))
	testing.expect(t, m.panes[1].is_minimized && m.panes[1].z == 1, "nothing changed")
	testing.expect_value(t, m.focused_pane_id, root)
	testing.expect(t, m.panes[0].is_focused)

	feature.multiplexer_show_pane(&m, &m.panes[1])
	testing.expect(t, !m.panes[1].is_minimized && m.panes[1].z > m.panes[2].z, "shown in front")
	testing.expect_value(t, m.focused_pane_id, root)

	testing.expect_value(t, feature.multiplexer_cycle_focus(&m), other)
	testing.expect_value(t, feature.multiplexer_cycle_focus(&m), root)
	testing.expect_value(t, feature.multiplexer_cycle_focus(&m, forward = false), other)
	testing.expect(t, feature.multiplexer_close_pane(&m, other, true))
	testing.expect_value(t, m.focused_pane_id, root) // not its neighbour
}

@test
test_popup_session_is_never_the_heir_of_the_focus :: proc(t: ^testing.T) {
	m: feature.Multiplexer
	feature.multiplexer_init(&m, test_provider())
	defer feature.multiplexer_destroy(&m, true)
	cfg := session.Session_Config{shell = "/bin/sh", rows = 24, cols = 80}
	popup := feature.multiplexer_create_terminal_pane(&m, cfg)
	closing := feature.multiplexer_create_terminal_pane(&m, cfg)
	tiled := feature.multiplexer_create_terminal_pane(&m, cfg)

	testing.expect(t, !feature.multiplexer_make_popup_session(&m, 99, 3, "x"), "no such pane")
	testing.expect(t, !feature.multiplexer_make_popup_session(&m, popup, 0, "x"), "no tab")
	testing.expect(t, !feature.pane_is_popup_session(feature.multiplexer_get_pane(&m, popup)))
	testing.expect(t, !feature.pane_is_popup_session(nil))
	testing.expect(t, feature.multiplexer_make_popup_session(&m, popup, 3, "logs"))
	p := feature.multiplexer_get_pane(&m, popup)
	testing.expect(t, feature.pane_is_popup_session(p) && p.is_floating)
	testing.expect_value(t, feature.pane_popup_title(p), "logs")

	testing.expect(t, feature.multiplexer_focus_pane(&m, closing))
	testing.expect(t, feature.multiplexer_close_pane(&m, closing, true))
	testing.expect_value(t, m.focused_pane_id, tiled)
	testing.expect(t, feature.multiplexer_close_pane(&m, tiled, true))
	testing.expect_value(t, m.focused_pane_id, u32(0)) // only the popup is left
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
