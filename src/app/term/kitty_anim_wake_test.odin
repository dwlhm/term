package term

import "core:testing"
import "core:time"

import scheduler "../../../packages/composer/scheduler"
import core_terminal "../../../packages/vt"
import extension "../../../packages/vt/extension"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

@(test)
test_kitty_anim_wake_deadline_and_damage :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	app.start_time = time.now()
	app.layout.tab_bar_anim_t = 1.0
	mux_feat.multiplexer_init(&app.mux, {})
	defer mux_feat.multiplexer_destroy(&app.mux, false)

	s := sess_feat.session_create({cols = 80, rows = 24}, 1, {})
	defer sess_feat.session_destroy(s)

	// Transmit 1x1 image, place it on Primary screen, add frame 2, set frame 1 gap = 500ms, run.
	core_terminal.terminal_feed_string(
		&s.term,
		"\x1b_Ga=T,i=1,f=32,s=1,v=1,q=2;ChQe/w==\x1b\\" +
		"\x1b_Ga=f,i=1,f=32,s=1,v=1,z=500,q=2;/wAA/w==\x1b\\" +
		"\x1b_Ga=a,i=1,r=1,z=500,s=3,q=2\x1b\\",
	)
	ks := core_terminal.terminal_kitty_state(&s.term)
	img := extension.kitty_graphics_get_image(rawptr(ks), 1)
	if !testing.expect(t, img != nil, "animated image 1 exists") do return

	pid := mux_feat.multiplexer_add_terminal_pane(&app.mux, s)
	pane := mux_feat.multiplexer_get_pane(&app.mux, pid)
	pane.rect = {0, 0, 800, 600}
	pane.is_focused = true

	// 1. Running animation, no damage, no cursor blink -> timeout <= 500ms (not -1/forever).
	now := time.now()
	now_ns := u64(time.duration_nanoseconds(time.diff(app.start_time, now)))
	now_unix_ms := time.to_unix_nanoseconds(now) / 1_000_000
	img.animation.last_tick_ms = now_unix_ms
	app.cursor.next_blink_ns = 0

	damaged := app_sync_kitty_anim_deadline(app, now_ns, now_unix_ms)
	testing.expect(t, !damaged, "future animation frame should not damage yet")
	wait_ms := app_compute_wait_timeout_ms(app, false)
	testing.expectf(t, wait_ms > 0 && wait_ms <= 500, "expected wait_ms in (0, 500], got %d", wait_ms)

	// 2. Earlier cursor deadline wins over animation deadline.
	app.cursor.next_blink_ns = now_ns + 100 * 1_000_000
	_ = app_sync_kitty_anim_deadline(app, now_ns, now_unix_ms)
	wait_cursor_ms := app_compute_wait_timeout_ms(app, false)
	testing.expectf(t, wait_cursor_ms > 0 && wait_cursor_ms <= 105, "expected earlier cursor deadline (~100ms), got %d", wait_cursor_ms)

	// 3. Once animation deadline passes, TERMINAL_LAYER_ID is damaged.
	app.cursor.next_blink_ns = 0
	passed_ns := now_ns + 600 * 1_000_000
	passed_unix_ms := now_unix_ms + 600
	damaged_after := app_sync_kitty_anim_deadline(app, passed_ns, passed_unix_ms)
	testing.expect(t, damaged_after, "elapsed animation deadline must report damaged")
	testing.expect(t, scheduler.scheduler_damage_has(&app.composer.sched, TERMINAL_LAYER_ID), "TERMINAL_LAYER_ID must be damaged")

	// 4. A pane too narrow for the terminal layer to draw is never ticked, so it
	// must not set a deadline: a due frame there would wake the loop forever.
	pane.rect = {0, 0, 8, 600}
	app.composer.sched = {}
	damaged_narrow := app_sync_kitty_anim_deadline(app, passed_ns, passed_unix_ms)
	testing.expect(t, !damaged_narrow, "a pane the terminal layer skips must not be damaged")
	testing.expect_value(t, app.composer.sched.next_deadline, u64(0))
}

@(test)
test_kitty_anim_deadline_helpers :: proc(t: ^testing.T) {
	testing.expect_value(t, app_merge_deadlines_ns(0, 0), u64(0))
	testing.expect_value(t, app_merge_deadlines_ns(0, 500), u64(500))
	testing.expect_value(t, app_merge_deadlines_ns(300, 0), u64(300))
	testing.expect_value(t, app_merge_deadlines_ns(300, 500), u64(300))
	testing.expect_value(t, app_merge_deadlines_ns(500, 300), u64(300))

	// Relative conversion from unix-ms to scheduler-ns
	testing.expect_value(t, app_unix_ms_to_deadline_ns(10_000_000, 1000, 1250), u64(260_000_000))
	testing.expect_value(t, app_unix_ms_to_deadline_ns(10_000_000, 1000, 900), u64(10_000_000))
}
