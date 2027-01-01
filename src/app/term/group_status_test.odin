package term

import "core:mem"
import "core:testing"
import chrome_splits "../../../packages/splits"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import proto "../../../packages/session_wire"
import tabs_feat "../../features/tabs"
import hl "../../../packages/headless"
import extension "../../../packages/vt/extension"

@test
test_app_pane_facts_uses_core_view :: proc(t: ^testing.T) {
	sess: sess_feat.Terminal_Session

	// Running row -> running
	sess_feat.session_set_core_view(&sess, proto.Session_Row{
		state = .Running,
	})
	f := app_pane_facts(&sess)
	testing.expect(t, f.running, "Running row reports running")
	testing.expect(t, !f.blocked && !f.program_error && !f.done, "Running row sets only running")
	testing.expect_value(t, tabs_feat.group_status_of(f), tabs_feat.Group_Status.Running)

	// Blocked row -> blocked (Waiting)
	sess_feat.session_set_core_view(&sess, proto.Session_Row{
		state = .Blocked,
	})
	f = app_pane_facts(&sess)
	testing.expect(t, f.blocked, "Blocked row reports blocked")
	testing.expect(t, !f.running && !f.program_error && !f.done, "Blocked row sets only blocked")
	testing.expect_value(t, tabs_feat.group_status_of(f), tabs_feat.Group_Status.Waiting)

	// Prompt + Error -> failed
	sess_feat.session_set_core_view(&sess, proto.Session_Row{
		state           = .Prompt,
		finish_seq      = 1,
		finish_status   = .Error,
		has_finish_code = true,
		finish_code     = 2,
	})
	f = app_pane_facts(&sess)
	testing.expect(t, f.program_error, "Prompt+Error reports program_error")
	testing.expect(t, !f.done, "Prompt+Error is not done")
	testing.expect_value(t, tabs_feat.group_status_of(f), tabs_feat.Group_Status.Failed)

	// Next command starts -> clears failed back to running
	sess_feat.session_set_core_view(&sess, proto.Session_Row{
		state         = .Running,
		finish_seq    = 1,
		finish_status = .Error,
	})
	testing.expect_value(t, tabs_feat.group_status_of(app_pane_facts(&sess)), tabs_feat.Group_Status.Running)

	// Prompt + Ok with unseen finish_seq -> done
	sess_feat.session_set_core_view(&sess, proto.Session_Row{
		state         = .Prompt,
		finish_seq    = 2,
		finish_status = .Ok,
	})
	sess.core_seen_seq = 1
	f = app_pane_facts(&sess)
	testing.expect(t, f.done, "Prompt+Ok with unseen seq reports done")
	testing.expect_value(t, tabs_feat.group_status_of(f), tabs_feat.Group_Status.Done)

	// Same with seen finish_seq -> idle
	sess.core_seen_seq = 2
	f = app_pane_facts(&sess)
	testing.expect(t, !f.done, "Prompt+Ok with seen seq is not done")
	testing.expect_value(t, tabs_feat.group_status_of(f), tabs_feat.Group_Status.Idle)

	// Idle + Ok with unseen finish_seq -> done
	sess_feat.session_set_core_view(&sess, proto.Session_Row{
		state         = .Idle,
		finish_seq    = 3,
		finish_status = .Ok,
	})
	testing.expect_value(t, tabs_feat.group_status_of(app_pane_facts(&sess)), tabs_feat.Group_Status.Done)

	// Exit with non-zero exit_code -> failed
	sess.exit = proto.Exit_Msg{code = 1}
	sess_feat.session_set_core_view(&sess, proto.Session_Row{
		state     = .Exit,
		exit_code = 1,
	})
	testing.expect_value(t, tabs_feat.group_status_of(app_pane_facts(&sess)), tabs_feat.Group_Status.Failed)
}

@test
test_app_pane_facts_falls_back_when_core_absent :: proc(t: ^testing.T) {
	sess: sess_feat.Terminal_Session
	testing.expect(t, !sess.core.has, "core.has starts false")

	sess.command_running = true
	testing.expect_value(t, tabs_feat.group_status_of(app_pane_facts(&sess)), tabs_feat.Group_Status.Running)

	sess.program_status.state = .Blocked
	testing.expect_value(t, tabs_feat.group_status_of(app_pane_facts(&sess)), tabs_feat.Group_Status.Waiting)

	sess.program_status.state = .Error
	testing.expect_value(t, tabs_feat.group_status_of(app_pane_facts(&sess)), tabs_feat.Group_Status.Failed)
}

// A spinner claims work: a program that is merely open does not get one.
@test
test_app_session_working :: proc(t: ^testing.T) {
	testing.expect(t, !app_session_working(nil), "no session")
	Case :: struct {
		name:     string,
		state:    proto.Session_State,
		source:   proto.State_Source,
		alt:      bool,
		progress: extension.Progress_State,
		want:     bool,
	}
	cases := [?]Case {
		{"a shell at its prompt", .Prompt, .Osc133, false, .None, false},
		{"a plain command", .Running, .Osc133, false, .None, true},
		{"a plain command without shell integration", .Running, .Pgrp, false, .None, true},
		{"an editor left open", .Running, .Osc133, true, .None, false},
		{"a full screen program that says it works", .Running, .Osc7501, true, .None, true},
		{"a full screen program that says it rests", .Idle, .Osc7501, true, .None, false},
		{"a full screen program with progress", .Running, .Pgrp, true, .Indeterminate, true},
		{"progress from a script the shell runs itself", .Prompt, .Pgrp, false, .Normal, true},
		{"paused progress", .Running, .Pgrp, false, .Paused, false},
		{"failed progress", .Running, .Pgrp, false, .Error, false},
		{"one that waits for the person", .Blocked, .Osc7501, false, .Normal, false},
	}
	for c in cases {
		sess: sess_feat.Terminal_Session
		_ = sess_feat.session_set_core_view(&sess, {state = c.state, source = c.source})
		sess.term.parser.in_alt_screen = c.alt
		sess.term.progress.state = c.progress
		testing.expectf(t, app_session_working(&sess) == c.want, "%s: want %v", c.name, c.want)
	}
}

@test
test_session_set_core_view_stores_row_fields :: proc(t: ^testing.T) {
	sess: sess_feat.Terminal_Session
	row := proto.Session_Row{
		state           = .Prompt,
		finish_seq      = 7,
		finish_status   = .Error,
		has_finish_code = true,
		finish_code     = 127,
	}
	testing.expect(t, sess_feat.session_set_core_view(&sess, row), "first update reports changed")
	testing.expect(t, sess.core.has, "core.has is set")
	testing.expect_value(t, sess.core.state, proto.Session_State.Prompt)
	testing.expect_value(t, sess.core.finish_seq, u32(7))
	testing.expect_value(t, sess.core.finish_status, proto.Finish_Status.Error)
	testing.expect_value(t, sess.core.has_finish_code, true)
	testing.expect_value(t, sess.core.finish_code, i32(127))
	testing.expect(t, !sess_feat.session_set_core_view(&sess, row), "identical repeat reports unchanged")
}

@test
test_app_mark_tab_seen_clears_done :: proc(t: ^testing.T) {
	mux: mux_feat.Multiplexer
	mux_feat.multiplexer_init(&mux, {}, {})
	defer mux_feat.multiplexer_destroy(&mux, false)

	tm: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tm)
	defer tabs_feat.tabs_manager_destroy(&tm)

	sess: sess_feat.Terminal_Session
	sess_feat.session_set_core_view(&sess, proto.Session_Row{state = .Running, finish_seq = 3, finish_status = .Ok})
	sess_feat.session_set_core_view(&sess, proto.Session_Row{
		state         = .Prompt,
		finish_seq    = 4,
		finish_status = .Ok,
	})
	pane_id := mux_feat.multiplexer_add_terminal_pane(&mux, &sess)
	_, _ = tabs_feat.tabs_manager_create_tab(&tm, "build", pane_id)
	defer mux.panes[0].session = nil // stack-allocated session; do not destroy in multiplexer_destroy

	tab := &tm.entries[0]
	testing.expect_value(t, app_tab_facts(tab, &mux).status, tabs_feat.Group_Status.Done)

	app_mark_tab_seen(tab, &mux)
	testing.expect_value(t, sess.core_seen_seq, u32(4))
	testing.expect_value(t, app_tab_facts(tab, &mux).status, tabs_feat.Group_Status.Idle)
}

// Commands that finished before this viewer showed the session are not news:
// a reattach after Term restarts must not mark every background tab "done".
@(test)
test_first_core_view_counts_as_seen :: proc(t: ^testing.T) {
	sess: sess_feat.Terminal_Session
	sess_feat.session_set_core_view(&sess, proto.Session_Row{state = .Prompt, finish_seq = 5, finish_status = .Ok})
	testing.expect(t, !app_pane_facts(&sess).done, "finishes before the first row are already seen")
	sess_feat.session_set_core_view(&sess, proto.Session_Row{state = .Prompt, finish_seq = 6, finish_status = .Ok})
	testing.expect(t, app_pane_facts(&sess).done, "a finish after the first row is done")
}

// Regression test: notifications increment notify_unread and app_mark_tab_seen clears them
// so a notification never leaves a pane Waiting forever.
@(test)
test_notification_unread_count_and_mark_tab_seen :: proc(t: ^testing.T) {
	mux: mux_feat.Multiplexer
	mux_feat.multiplexer_init(&mux, {}, {})
	defer mux_feat.multiplexer_destroy(&mux, false)

	tm: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tm)
	defer tabs_feat.tabs_manager_destroy(&tm)

	active_sess: sess_feat.Terminal_Session
	sess_feat.session_set_core_view(&active_sess, proto.Session_Row{state = .Prompt})

	bg_sess: sess_feat.Terminal_Session
	// Fallback path (core.has == false) to verify both paths clear unread.

	p0 := mux_feat.multiplexer_add_terminal_pane(&mux, &active_sess)
	p1 := mux_feat.multiplexer_add_terminal_pane(&mux, &bg_sess)
	_, _ = tabs_feat.tabs_manager_create_tab(&tm, "active", p0)
	_, _ = tabs_feat.tabs_manager_create_tab(&tm, "bg", p1)
	defer {
		mux.panes[0].session = nil
		mux.panes[1].session = nil
	}
	_ = tabs_feat.tabs_manager_select_tab(&tm, 0)

	// Notify active and background sessions twice each.
	hl.model_notify(&active_sess, {})
	hl.model_notify(&active_sess, {})
	testing.expect_value(t, active_sess.notify_unread, u32(2))
	testing.expect(t, app_pane_facts(&active_sess).notified, "notify_unread > 0 sets notified (core path)")
	f0 := app_tab_facts(&tm.entries[0], &mux)
	testing.expect_value(t, f0.unread, u32(2))
	testing.expect_value(t, f0.status, tabs_feat.Group_Status.Waiting)

	hl.model_notify(&bg_sess, {})
	hl.model_notify(&bg_sess, {})
	testing.expect_value(t, bg_sess.notify_unread, u32(2))
	testing.expect(t, app_pane_facts(&bg_sess).notified, "notify_unread > 0 sets notified (fallback path)")
	f1 := app_tab_facts(&tm.entries[1], &mux)
	testing.expect_value(t, f1.unread, u32(2))
	testing.expect_value(t, f1.status, tabs_feat.Group_Status.Waiting)

	// Active tab is seen immediately on tick; background tab keeps its unread count.
	app_mark_active_tab_seen(&tm, &mux)
	testing.expect_value(t, active_sess.notify_unread, u32(0))
	testing.expect(t, !app_pane_facts(&active_sess).notified, "notified must be false after seen")
	f0 = app_tab_facts(&tm.entries[0], &mux)
	testing.expect_value(t, f0.unread, u32(0))
	testing.expect_value(t, f0.status, tabs_feat.Group_Status.Idle)
	testing.expect_value(t, bg_sess.notify_unread, u32(2))

	// Marking the background tab seen clears its unread and drops Waiting -> Idle.
	app_mark_tab_seen(&tm.entries[1], &mux)
	testing.expect_value(t, bg_sess.notify_unread, u32(0))
	testing.expect(t, !app_pane_facts(&bg_sess).notified, "notified must be false after app_mark_tab_seen")
	f1 = app_tab_facts(&tm.entries[1], &mux)
	testing.expect_value(t, f1.unread, u32(0))
	testing.expect_value(t, f1.status, tabs_feat.Group_Status.Idle)

	// Blocked reports via app_tab_facts.
	testing.expect(t, !app_tab_facts(&tm.entries[0], &mux).blocked, "prompt tab is not blocked")
	sess_feat.session_set_core_view(&active_sess, proto.Session_Row{state = .Blocked})
	testing.expect(t, app_tab_facts(&tm.entries[0], &mux).blocked, "blocked pane makes tab blocked")
}

@(test)
test_app_tab_facts_three_panes :: proc(t: ^testing.T) {
	mux: mux_feat.Multiplexer
	mux_feat.multiplexer_init(&mux, {}, {})
	defer mux_feat.multiplexer_destroy(&mux, false)

	tm: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tm)
	defer tabs_feat.tabs_manager_destroy(&tm)

	s0, s1, s2: sess_feat.Terminal_Session
		p0 := mux_feat.multiplexer_add_terminal_pane(&mux, &s0)
	p1 := mux_feat.multiplexer_add_terminal_pane(&mux, &s1)
	p2 := mux_feat.multiplexer_add_terminal_pane(&mux, &s2)
	defer {
		mux.panes[0].session = nil
		mux.panes[1].session = nil
		mux.panes[2].session = nil
	}

	_, _ = tabs_feat.tabs_manager_create_tab(&tm, "work", p0)
	tab := &tm.entries[0]
	// Build a 3-pane split tree: [p0, [p1, p2]], with p1 focused.
	_, right := chrome_splits.split_node_split(tab.split_tree, .Horizontal, 0.5, p1, tm.allocator)
	_, _ = chrome_splits.split_node_split(right, .Vertical, 0.5, p2, tm.allocator)
	tab.active_pane_id = p1

	// 1. Blocked + unread across panes.
	sess_feat.session_set_core_view(&s0, proto.Session_Row{state = .Running})
	sess_feat.session_set_core_view(&s1, proto.Session_Row{state = .Blocked})
	sess_feat.session_set_core_view(&s2, proto.Session_Row{state = .Prompt})
	s0.notify_unread = 2
	s2.notify_unread = 5

	f := app_tab_facts(tab, &mux)
	testing.expect_value(t, f.status, tabs_feat.Group_Status.Waiting)
	testing.expect(t, f.blocked, "blocked pane sets tab blocked")
	testing.expect_value(t, f.unread, u32(7))
	testing.expect_value(t, f.first_pane_id, p0)
	testing.expect_value(t, f.pane_count, 3)

	// 2. Failed wins over Blocked and Running.
	sess_feat.session_set_core_view(&s2, proto.Session_Row{
		state         = .Prompt,
		finish_seq    = 1,
		finish_status = .Error,
	})
	f = app_tab_facts(tab, &mux)
	testing.expect_value(t, f.status, tabs_feat.Group_Status.Failed)
	testing.expect(t, f.blocked, "blocked remains true alongside failed")

	// 3. Focused-pane progress preferred; falls back to tree pane order when focused has none.
	s0.term.progress = {state = .Normal, value = 20}
	s1.term.progress = {state = .Normal, value = 75}
	s2.term.progress = {state = .Paused, value = 50}
	f = app_tab_facts(tab, &mux)
	testing.expect_value(t, f.progress, Tab_Progress{state = .Normal, value = 75})

	s1.term.progress = {state = .None, value = 0}
	f = app_tab_facts(tab, &mux)
	testing.expect_value(t, f.progress, Tab_Progress{state = .Normal, value = 20})

	s0.term.progress = {state = .None, value = 0}
	f = app_tab_facts(tab, &mux)
	testing.expect_value(t, f.progress, Tab_Progress{state = .Paused, value = 50})

	// 4. Unread sum saturates at max(u32).
	s0.notify_unread = max(u32) - 5
	s1.notify_unread = 10
	s2.notify_unread = 3
	f = app_tab_facts(tab, &mux)
	testing.expect_value(t, f.unread, max(u32))

	// 5. app_mark_tab_seen clears all 3 panes.
	app_mark_tab_seen(tab, &mux)
	testing.expect_value(t, app_tab_facts(tab, &mux).unread, u32(0))
}

@(test)
test_top_bar_and_tab_facts_zero_heap_alloc_per_frame :: proc(t: ^testing.T) {
	mux: mux_feat.Multiplexer
	mux_feat.multiplexer_init(&mux, {}, {})
	defer mux_feat.multiplexer_destroy(&mux, false)

	tm: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tm)
	defer tabs_feat.tabs_manager_destroy(&tm)

	N :: 6
	sessions: [N + 2]sess_feat.Terminal_Session
	for i in 0..<len(sessions) {
		sessions[i].notify_unread = u32(i % 3)
		sessions[i].term.progress = {state = .Normal if i % 2 == 0 else .None, value = u8(i * 10)}
		sess_feat.session_set_core_view(&sessions[i], proto.Session_Row{
			state = .Running if i % 2 == 0 else .Blocked,
		})
	}

	pane_ids: [N + 2]u32
	for i in 0..<len(sessions) {
		pane_ids[i] = mux_feat.multiplexer_add_terminal_pane(&mux, &sessions[i])
	}
	defer {
		for i in 0..<len(mux.panes) {
			mux.panes[i].session = nil
		}
	}

	for i in 0..<N {
		_, _ = tabs_feat.tabs_manager_create_tab(&tm, "tab", pane_ids[i])
	}
	// Give tab 0 a 3-pane split tree to exercise tree traversal too.
	_, r := chrome_splits.split_node_split(tm.entries[0].split_tree, .Horizontal, 0.5, pane_ids[N], tm.allocator)
	_, _ = chrome_splits.split_node_split(r, .Vertical, 0.5, pane_ids[N + 1], tm.allocator)
	tm.entries[0].active_pane_id = pane_ids[N]

	g1, _ := tabs_feat.tabs_manager_create_group(&tm, "alpha", .Named)
	g2, _ := tabs_feat.tabs_manager_create_group(&tm, "beta", .Named)
	_ = tabs_feat.tabs_manager_assign_tab_group(&tm, tm.entries[0].id, g1, true)
	_ = tabs_feat.tabs_manager_assign_tab_group(&tm, tm.entries[1].id, g1, true)
	_ = tabs_feat.tabs_manager_assign_tab_group(&tm, tm.entries[3].id, g2, true)
	_ = tabs_feat.tabs_manager_assign_tab_group(&tm, tm.entries[4].id, g2, true)

	layout: Layout_State
	layout.screen_w = 1400
	layout.screen_h = 900
	layout.metrics.scale = 1.0
	layout.top_bar_anim_t = 1.0

	layout.metrics.top_bar_height = 40

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	prev_alloc := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = prev_alloc

	for _ in 0..<4 {
		props, prop_ok := identity_pill_view_props(&layout, &tm)
		testing.expect(t, prop_ok, "identity_pill_view_props must succeed")
		testing.expect_value(t, props.group_name, "alpha")
		testing.expect(t, gui_pill_geometry(nil, props).visible, "pill must resolve")
		for &tab in tm.entries do _ = app_tab_facts(&tab, &mux)
		free_all(context.temp_allocator)
	}

	testing.expect_value(t, track.total_allocation_count, 0)
	testing.expect_value(t, len(track.allocation_map), 0)
}
