package pty_tests

// The PTY package depends on base: and core: only: no Term package, and so no
// Term policy (whose environment a program gets is its caller's). Linking a
// system library with `foreign import "system:…"` is the OS, not a package,
// and is allowed.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(private = "file")
_bad_imports :: proc(dir: string) -> (bad: [dynamic]string) {
	bad.allocator = context.temp_allocator
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		append(&bad, fmt.tprintf("%s: cannot read (%v)", dir, err))
		return
	}
	for e in entries {
		if !strings.has_suffix(e.name, ".odin") do continue
		data, read_err := os.read_entire_file_from_path(e.fullpath, context.temp_allocator)
		if read_err != nil {
			append(&bad, fmt.tprintf("%s: cannot read (%v)", e.name, read_err))
			continue
		}
		text := string(data)
		for line in strings.split_lines_iterator(&text) {
			l := strings.trim_space(line)
			open, close := strings.index_byte(l, '"'), strings.last_index_byte(l, '"')
			if !strings.has_prefix(l, "import ") || open < 0 || close <= open do continue
			path := l[open + 1:close]
			if strings.has_prefix(path, "base:") || strings.has_prefix(path, "core:") do continue
			append(&bad, fmt.tprintf("%s: %s", e.name, l))
		}
	}
	return
}

@(test)
test_package_imports_only_base_and_core :: proc(t: ^testing.T) {
	for bad in _bad_imports(#directory + "/..") do testing.expectf(t, false, "packages/pty imports %s", bad)
}
