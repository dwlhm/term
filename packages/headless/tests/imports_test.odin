package headless_tests

// headless is sans-I/O (Term core Spec v0, tab headless): no socket, poll or
// clock of its own. It imports the VT, state_sync, the PTY's types and core:
// without os, sys, time or thread.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(private = "file")
ALLOWED_PACKAGES :: [?]string{`"../vt"`, `"../vt/`, `"../state_sync"`, `"../state_sync/`, `"../pty"`}

@(private = "file")
FORBIDDEN_CORE :: [?]string{`"core:os`, `"core:sys/`, `"core:time`, `"core:thread`}

@(private = "file")
_allowed :: proc(path: string) -> bool {
	if strings.has_prefix(path, `"base:`) do return true
	if strings.has_prefix(path, `"core:`) {
		for f in FORBIDDEN_CORE do if strings.has_prefix(path, f) do return false
		return true
	}
	for a in ALLOWED_PACKAGES do if strings.has_prefix(path, a) do return true
	return false
}

@(test)
test_package_is_sans_io :: proc(t: ^testing.T) {
	entries, err := os.read_all_directory_by_path(#directory + "/..", context.temp_allocator)
	if !testing.expectf(t, err == nil, "cannot read the package (%v)", err) do return
	for e in entries {
		if !strings.has_suffix(e.name, ".odin") do continue
		data, read_err := os.read_entire_file_from_path(e.fullpath, context.temp_allocator)
		if !testing.expectf(t, read_err == nil, "%s: cannot read (%v)", e.name, read_err) do continue
		text := string(data)
		for line in strings.split_lines_iterator(&text) {
			l := strings.trim_space(line)
			open := strings.index_byte(l, '"')
			if !strings.has_prefix(l, "import ") || open < 0 do continue
			testing.expect(t, _allowed(l[open:]), fmt.tprintf("packages/headless imports %s: %s", e.name, l))
		}
	}
}
