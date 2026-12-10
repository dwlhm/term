package terminal_tests

// Core spec V2/V3 guard: the engine reads no clock, starts no thread and
// touches no file system: time comes from its embedder (terminal_set_clock),
// bytes outside the stream through its Media_Loader (packages/vt_media).
// Walks packages/vt except its tests and the unicode_width generators, which
// are tools, not the engine.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(private = "file")
FORBIDDEN_IMPORTS :: [?]string{"core:time", "core:thread", "core:os", "core:sys/"}

@(private = "file")
SKIPPED_DIRS :: [?]string{"tests", "gen", "reference"}

@(private = "file")
_forbidden_in :: proc(dir: string, bad: ^[dynamic]string) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		append(bad, fmt.tprintf("%s: cannot read (%v)", dir, err))
		return
	}
	skipped := SKIPPED_DIRS
	forbidden := FORBIDDEN_IMPORTS
	for e in entries {
		if e.type == .Directory {
			skip := false
			for s in skipped do skip ||= e.name == s
			if !skip do _forbidden_in(e.fullpath, bad)
			continue
		}
		if !strings.has_suffix(e.name, ".odin") do continue
		data, read_err := os.read_entire_file_from_path(e.fullpath, context.temp_allocator)
		if read_err != nil do continue
		text := string(data)
		for line in strings.split_lines_iterator(&text) {
			l := strings.trim_space(line)
			if !strings.has_prefix(l, "import ") do continue
			for f in forbidden {
				if strings.contains(l, fmt.tprintf("\"%s", f)) {
					rel, _ := filepath.rel(#directory + "/..", e.fullpath, context.temp_allocator)
					append(bad, fmt.tprintf("%s: %s", rel, l))
				}
			}
		}
	}
}

@(test)
test_V2_V3_engine_reads_no_clock_thread_or_files :: proc(t: ^testing.T) {
	bad := make([dynamic]string, context.temp_allocator)
	_forbidden_in(#directory + "/..", &bad)
	for b in bad do testing.expectf(t, false, "packages/vt imports %s", b)
}
