package feature_session_core_tests

// TERM_CORE_GRACE_MS (100 ms here, see tiers_start) shortens how long the
// core stays once it is empty again; it never shortens the wait for its first
// viewer. A loaded machine can take longer than 100 ms to schedule that viewer:
// the core had exited, view_open returned nil, and a test using it crashed.

import "core:sync"
import "core:testing"
import "core:time"

@(test)
test_core_waits_for_its_first_viewer_past_the_idle_grace :: proc(t: ^testing.T) {
	tiers := tiers_start()
	time.sleep(400 * time.Millisecond) // the first viewer is late: 4× the idle grace
	v := view_open()
	testing.expect(t, v != nil, "the core still serves its late first viewer")
	if v != nil do view_close(v)
	// served and empty again: the short idle grace applies, not the start one
	deadline := time.tick_now()._nsec + 1500 * 1_000_000
	for !sync.atomic_load(&tiers.core_done) && time.tick_now()._nsec < deadline do time.sleep(5 * time.Millisecond)
	testing.expect(t, sync.atomic_load(&tiers.core_done), "the core ends within the idle grace once its viewer left")
	testing.expect(t, tiers_stop(tiers), "tiers end")
}
