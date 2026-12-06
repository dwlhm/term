#+build !darwin
package harness_helper

// High-resolution timing for harnesses off macOS: core:time tick_now.
// macOS: timing_darwin.odin.

import "core:time"

platform_now :: proc() -> i64 {
	return time.tick_now()._nsec
}

platform_ticks_to_ns :: proc(ticks: i64) -> i64 {
	return ticks
}
