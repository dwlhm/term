package session_wire_tests

// session_wire is the core.sock contract alone: it imports base:, core: and
// the field codec (packages/ipc/codec), never the transport itself (sockets,
// poll), the VT, the PTY, a GUI or Term's runtime (where the session dir is,
// how tiers start). It does no I/O, so headless can speak it.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(private = "file")
ALLOWED_PACKAGE :: `"../ipc/codec"`

@(private = "file")
FORBIDDEN_CORE :: [?]string{`"core:os`, `"core:sys/`, `"core:net`, `"core:thread`, `"core:sync`}

@(test)
test_package_imports_only_core_and_codec :: proc(t: ^testing.T) {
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
			path := l[open:]
			io := false
			for f in FORBIDDEN_CORE do io ||= strings.has_prefix(path, f)
			if !io && (strings.has_prefix(path, `"base:`) || strings.has_prefix(path, `"core:`) || path == ALLOWED_PACKAGE) do continue
			testing.expect(t, false, fmt.tprintf("packages/session_wire imports %s: %s", e.name, l))
		}
	}
}
