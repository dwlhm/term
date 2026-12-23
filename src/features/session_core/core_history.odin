package feature_session_core

import "core:fmt"
import rt "../session_runtime"
// core_start_history spawns `libexec/term/history` once detached.
// A failed spawn is logged; the core runs on without history.
core_start_history :: proc() {
	log_buf: [256]u8
	log_path, log_err := rt.log_path(log_buf[:], rt.HISTORY_LOG)
	if log_err.kind != .None {
		fmt.eprintfln("core: warning: no history tier: %s", log_err.reason)
		return
	}
	if !rt.spawn_self_as(rt.TIER_HISTORY_ARGV0, {}, log_path) {
		fmt.eprintln("core: warning: failed to spawn history tier")
	}
}
