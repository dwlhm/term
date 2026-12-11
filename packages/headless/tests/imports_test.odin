package headless_tests

// headless is sans-I/O (Term core Spec v0, tab headless): no socket, poll or
// clock of its own. It and its subpackages (elements/) import the VT,
// state_sync, the PTY's types, term's message formats (session_wire, which
// encodes with ipc/codec) and core: without os, sys, time or thread. Never
// the transport (packages/ipc): an embedder moves the bytes.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

// ALLOWED_PACKAGES: repo-relative package roots headless may import (each
// with its subpackages).
@(private = "file")
ALLOWED_PACKAGES :: [?]string{
	"packages/headless", "packages/vt", "packages/state_sync", "packages/pty",
	"packages/session_wire", "packages/ipc/codec",
}

@(private = "file")
FORBIDDEN_CORE :: [?]string{"core:os", "core:sys/", "core:time", "core:thread"}

@(private = "file")
TESTS_DIR :: "tests"

@(private = "file")
REPO_ROOT :: #directory + "/../../.."

@(private = "file")
_allowed :: proc(dir, path: string) -> bool {
	if strings.has_prefix(path, "base:") do return true
	if strings.has_prefix(path, "core:") {
		for f in FORBIDDEN_CORE do if strings.has_prefix(path, f) do return false
		return true
	}
	root, _ := filepath.abs(REPO_ROOT, context.temp_allocator)
	joined, _ := filepath.join({dir, path}, context.temp_allocator)
	target, _ := filepath.abs(joined, context.temp_allocator)
	rel, err := filepath.rel(root, target, context.temp_allocator)
	if err != nil do return false
	for a in ALLOWED_PACKAGES do if rel == a || strings.has_prefix(rel, strings.concatenate({a, "/"}, context.temp_allocator)) do return true
	return false
}

@(private = "file")
_check_dir :: proc(t: ^testing.T, dir: string) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if !testing.expectf(t, err == nil, "cannot read %s (%v)", dir, err) do return
	for e in entries {
		if e.type == .Directory {
			if e.name != TESTS_DIR do _check_dir(t, e.fullpath)
			continue
		}
		if !strings.has_suffix(e.name, ".odin") do continue
		data, read_err := os.read_entire_file_from_path(e.fullpath, context.temp_allocator)
		if !testing.expectf(t, read_err == nil, "%s: cannot read (%v)", e.name, read_err) do continue
		text := string(data)
		for line in strings.split_lines_iterator(&text) {
			l := strings.trim_space(line)
			open, close := strings.index_byte(l, '"'), strings.last_index_byte(l, '"')
			if !strings.has_prefix(l, "import ") || open < 0 || close <= open do continue
			testing.expect(t, _allowed(dir, l[open + 1:close]), fmt.tprintf("packages/headless imports %s: %s", e.fullpath, l))
		}
	}
}

@(test)
test_package_is_sans_io :: proc(t: ^testing.T) {
	_check_dir(t, #directory + "/..")
}
