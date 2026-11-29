package feature_session_core

import "core:fmt"
import proto "../session_proto"

// core_start_history spawns `libexec/term/history` once detached.
// A failed spawn is logged; the core runs on without history.
core_start_history :: proc() {
	log_buf: [256]u8
	log_path := proto.log_path(log_buf[:], proto.HISTORY_LOG)
	if !proto.spawn_self_as(proto.TIER_HISTORY_ARGV0, {}, log_path) {
		fmt.eprintln("core: warning: failed to spawn history tier")
	}
}
