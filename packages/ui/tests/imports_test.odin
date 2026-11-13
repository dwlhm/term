package ui_tests

// P38 boundary guard: packages/ui (and its subpackages draw_list, splits) may only
// import base:, core:, and its own subpackages (ZERO src/, vendor:, or platform/).

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(private = "file")
_bad_imports :: proc(dir: string, allowed_extra: []string) -> (bad: [dynamic]string) {
	bad.allocator = context.temp_allocator
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		append(&bad, fmt.tprintf("%s: cannot read (%v)", dir, err))
		return
	}
	for e in entries {
		if !strings.has_suffix(e.name, ".odin") do continue
		data, read_err := os.read_entire_file_from_path(e.fullpath, context.temp_allocator)
		if read_err != nil do continue
		text := string(data)
		for line in strings.split_lines_iterator(&text) {
			l := strings.trim_space(line)
			if strings.has_prefix(l, "//") do continue
			open, close := strings.index_byte(l, '"'), strings.last_index_byte(l, '"')
			if !strings.has_prefix(l, "import ") || open < 0 || close <= open do continue
			path := l[open + 1:close]
			if strings.has_prefix(path, "base:") || strings.has_prefix(path, "core:") do continue
			allowed := false
			for extra in allowed_extra {
				if path == extra {
					allowed = true
					break
				}
			}
			if allowed do continue
			append(&bad, fmt.tprintf("%s: %s", e.name, l))
		}
	}
	return
}

@(test)
test_P38_ui_packages_import_only_base_core_and_subpackages :: proc(t: ^testing.T) {
	for bad in _bad_imports(#directory + "/..", {"draw_list", "splits", "./draw_list", "./splits"}) {
		testing.expectf(t, false, "packages/ui imports %s", bad)
	}
	for bad in _bad_imports(#directory + "/../draw_list", {}) {
		testing.expectf(t, false, "packages/ui/draw_list imports %s", bad)
	}
	for bad in _bad_imports(#directory + "/../splits", {"../draw_list"}) {
		testing.expectf(t, false, "packages/ui/splits imports %s", bad)
	}
}
