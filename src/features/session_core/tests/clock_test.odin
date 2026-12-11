package feature_session_core_tests

// The core acts at its clock (Core_Clock), stamped by its runner: only
// core_clock_read, in core.odin, reads the system clock, so the session logic
// runs at any time a test gives it.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(private = "file")
CLOCK_READS :: [?]string{"time.now(", "time.tick_now("}

@(private = "file")
CLOCK_FILE :: "core.odin"

@(test)
test_only_core_clock_read_reads_the_clock :: proc(t: ^testing.T) {
	entries, err := os.read_all_directory_by_path(#directory + "/..", context.temp_allocator)
	if !testing.expectf(t, err == nil, "cannot read the package (%v)", err) do return
	for e in entries {
		if !strings.has_suffix(e.name, ".odin") || e.name == CLOCK_FILE do continue
		data, read_err := os.read_entire_file_from_path(e.fullpath, context.temp_allocator)
		if !testing.expectf(t, read_err == nil, "%s: cannot read (%v)", e.name, read_err) do continue
		for r in CLOCK_READS {
			testing.expect(t, !strings.contains(string(data), r), fmt.tprintf("%s reads the clock (%s): use c.clock or core_clock_read", e.name, r))
		}
	}
}
