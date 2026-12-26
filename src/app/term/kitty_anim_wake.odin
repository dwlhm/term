package term

import pipeline "../../../packages/composer/pipeline"
import scheduler "../../../packages/composer/scheduler"
import kitty_render "../../core/render/terminal/kitty"

// app_merge_deadlines_ns returns the earliest non-zero deadline (0 = none).
app_merge_deadlines_ns :: proc(a, b: u64) -> u64 {
	if a == 0 do return b
	if b == 0 do return a
	return min(a, b)
}

// app_unix_ms_to_deadline_ns converts an animation unix-ms due timestamp into
// the scheduler's monotonic ns clock via the remaining duration.
app_unix_ms_to_deadline_ns :: proc(now_ns: u64, now_unix_ms, due_unix_ms: i64) -> u64 {
	if due_unix_ms <= now_unix_ms do return max(u64(1), now_ns)
	return now_ns + u64(due_unix_ms - now_unix_ms) * 1_000_000
}

// app_kitty_anim_next_due_ms returns the earliest unix-ms timestamp over all
// visible terminal panes that have an active animated kitty image placed on
// their current screen.
app_kitty_anim_next_due_ms :: proc(app: ^Term_App) -> (due_ms: i64, has_floating: bool, ok: bool) {
	if app == nil do return 0, false, false
	for &pane in app.mux.panes {
		if !app_pane_rasterizes(app, &pane) do continue
		p_due, p_ok := kitty_render.kitty_renderer_next_anim_due_ms(&pane.session.term)
		if !p_ok do continue
		if !ok || p_due < due_ms {
			due_ms = p_due
			ok = true
		}
		if pane.is_floating do has_floating = true
	}
	return due_ms, has_floating, ok
}

// app_recompute_next_deadline merges cursor blink and kitty animation deadlines
// into app.composer.sched.next_deadline without marking any layer damaged.
app_recompute_next_deadline :: proc(app: ^Term_App, now_ns: u64, now_unix_ms: i64) {
	if app == nil do return
	earliest_ms, _, has_anim := app_kitty_anim_next_due_ms(app)
	anim_deadline_ns: u64 = app_unix_ms_to_deadline_ns(now_ns, now_unix_ms, earliest_ms) if has_anim else 0
	merged := app_merge_deadlines_ns(app.cursor.next_blink_ns, anim_deadline_ns)
	scheduler.scheduler_set_deadline(&app.composer.sched, merged)
}

// app_sync_kitty_anim_deadline merges the earliest kitty animation deadline
// with cursor blink into the Frame_Scheduler, and when an animation frame is
// due marks TERMINAL_LAYER_ID (and POPUP_LAYER_ID if floating) dirty & damaged.
app_sync_kitty_anim_deadline :: proc(app: ^Term_App, now_ns: u64, now_unix_ms: i64) -> (damaged: bool) {
	if app == nil do return false
	earliest_ms, has_floating, has_anim := app_kitty_anim_next_due_ms(app)
	anim_deadline_ns: u64 = app_unix_ms_to_deadline_ns(now_ns, now_unix_ms, earliest_ms) if has_anim else 0
	merged := app_merge_deadlines_ns(app.cursor.next_blink_ns, anim_deadline_ns)
	scheduler.scheduler_set_deadline(&app.composer.sched, merged)

	if has_anim && (earliest_ms <= now_unix_ms || now_ns >= anim_deadline_ns) {
		pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, TERMINAL_LAYER_ID)
		scheduler.scheduler_mark_damage(&app.composer.sched, TERMINAL_LAYER_ID)
		if has_floating {
			pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, POPUP_LAYER_ID)
			scheduler.scheduler_mark_damage(&app.composer.sched, POPUP_LAYER_ID)
		}
		return true
	}
	return false
}
