package term

import "core:testing"
import comp "../../../packages/ui/components"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import proto "../../features/session_proto"
import tabs_feat "../../features/tabs"

@test
test_app_pane_facts_uses_core_view :: proc(t: ^testing.T) {
	sess: sess_feat.Terminal_Session
	sess.info.alive = true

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
	sess.info.alive = false
	sess.info.exit_code = 1
	sess_feat.session_set_core_view(&sess, proto.Session_Row{
		state     = .Exit,
		exit_code = 1,
	})
	testing.expect_value(t, tabs_feat.group_status_of(app_pane_facts(&sess)), tabs_feat.Group_Status.Failed)
}

@test
test_app_pane_facts_falls_back_when_core_absent :: proc(t: ^testing.T) {
	sess: sess_feat.Terminal_Session
	sess.info.alive = true
	testing.expect(t, !sess.core.has, "core.has starts false")

	sess.command_running = true
	testing.expect_value(t, tabs_feat.group_status_of(app_pane_facts(&sess)), tabs_feat.Group_Status.Running)

	sess.program_status.state = .Blocked
	testing.expect_value(t, tabs_feat.group_status_of(app_pane_facts(&sess)), tabs_feat.Group_Status.Waiting)

	sess.program_status.state = .Error
	testing.expect_value(t, tabs_feat.group_status_of(app_pane_facts(&sess)), tabs_feat.Group_Status.Failed)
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
	tabs_feat.tabs_manager_init(&tm, {0, 0, 800, 40})
	defer tabs_feat.tabs_manager_destroy(&tm)

	sess: sess_feat.Terminal_Session
	sess.info.alive = true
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
	testing.expect_value(t, app_tab_status(tab, &mux), tabs_feat.Group_Status.Done)
	testing.expect_value(t, tab_group_label_status(.Done), comp.Group_Label_Status.Done)

	app_mark_tab_seen(tab, &mux)
	testing.expect_value(t, sess.core_seen_seq, u32(4))
	testing.expect_value(t, app_tab_status(tab, &mux), tabs_feat.Group_Status.Idle)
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
	tabs_feat.tabs_manager_init(&tm, {0, 0, 800, 40})
	defer tabs_feat.tabs_manager_destroy(&tm)

	active_sess: sess_feat.Terminal_Session
	active_sess.info.alive = true
	sess_feat.session_set_core_view(&active_sess, proto.Session_Row{state = .Prompt})

	bg_sess: sess_feat.Terminal_Session
	bg_sess.info.alive = true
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
	sess_feat.session_notify(&active_sess, {})
	sess_feat.session_notify(&active_sess, {})
	testing.expect_value(t, active_sess.notify_unread, u32(2))
	testing.expect(t, app_pane_facts(&active_sess).notified, "notify_unread > 0 sets notified (core path)")
	testing.expect_value(t, app_tab_unread(&tm.entries[0], &mux), u32(2))
	testing.expect_value(t, app_tab_status(&tm.entries[0], &mux), tabs_feat.Group_Status.Waiting)

	sess_feat.session_notify(&bg_sess, {})
	sess_feat.session_notify(&bg_sess, {})
	testing.expect_value(t, bg_sess.notify_unread, u32(2))
	testing.expect(t, app_pane_facts(&bg_sess).notified, "notify_unread > 0 sets notified (fallback path)")
	testing.expect_value(t, app_tab_unread(&tm.entries[1], &mux), u32(2))
	testing.expect_value(t, app_tab_status(&tm.entries[1], &mux), tabs_feat.Group_Status.Waiting)

	// Active tab is seen immediately on tick; background tab keeps its unread count.
	app_mark_active_tab_seen(&tm, &mux)
	testing.expect_value(t, active_sess.notify_unread, u32(0))
	testing.expect(t, !app_pane_facts(&active_sess).notified, "notified must be false after seen")
	testing.expect_value(t, app_tab_unread(&tm.entries[0], &mux), u32(0))
	testing.expect_value(t, app_tab_status(&tm.entries[0], &mux), tabs_feat.Group_Status.Idle)
	testing.expect_value(t, bg_sess.notify_unread, u32(2))

	// Marking the background tab seen clears its unread and drops Waiting -> Idle.
	app_mark_tab_seen(&tm.entries[1], &mux)
	testing.expect_value(t, bg_sess.notify_unread, u32(0))
	testing.expect(t, !app_pane_facts(&bg_sess).notified, "notified must be false after app_mark_tab_seen")
	testing.expect_value(t, app_tab_unread(&tm.entries[1], &mux), u32(0))
	testing.expect_value(t, app_tab_status(&tm.entries[1], &mux), tabs_feat.Group_Status.Idle)

	// Blocked reports via app_tab_blocked.
	testing.expect(t, !app_tab_blocked(&tm.entries[0], &mux), "prompt tab is not blocked")
	sess_feat.session_set_core_view(&active_sess, proto.Session_Row{state = .Blocked})
	testing.expect(t, app_tab_blocked(&tm.entries[0], &mux), "blocked pane makes tab blocked")
}
