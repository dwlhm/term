package pty_tests

// The PTY package and its drivers depend on base:, core:, and packages/wait
// only: no Term package and never packages/ipc (I24), so no Term policy
// (whose environment a program gets is its caller's). Linking a system library
// with `foreign import "system:…"` is the OS, not a package, and is allowed.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(private = "file")
_collect_odin_files :: proc(dir: string, out: ^[dynamic]string, skip_tests := false) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for e in entries {
		if e.type == .Directory {
			if skip_tests && e.name == "tests" do continue
			_collect_odin_files(e.fullpath, out, skip_tests)
			continue
		}
		if e.type != .Regular || !strings.has_suffix(e.name, ".odin") do continue
		if skip_tests && strings.has_suffix(e.name, "_test.odin") do continue
		append(out, e.fullpath)
	}
}

@(private = "file")
_check_imports_in_file :: proc(packages_root, fullpath: string, allow_wait, allow_wait_sub, allow_pty_sub: bool, bad: ^[dynamic]string) {
	data, read_err := os.read_entire_file_from_path(fullpath, context.temp_allocator)
	if read_err != nil {
		append(bad, fmt.tprintf("%s: cannot read (%v)", fullpath, read_err))
		return
	}
	file_dir := filepath.dir(fullpath)
	norm_root, _ := strings.replace_all(packages_root, "\\", "/", context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		l := strings.trim_space(line)
		open, close := strings.index_byte(l, '"'), strings.last_index_byte(l, '"')
		if !strings.has_prefix(l, "import ") || open < 0 || close <= open do continue
		path := l[open + 1:close]
		if strings.has_prefix(path, "base:") || strings.has_prefix(path, "core:") do continue
		if !strings.contains_rune(path, ':') {
			resolved, _ := filepath.clean(fmt.tprintf("%s/%s", file_dir, path), context.temp_allocator)
			norm_resolved, _ := strings.replace_all(resolved, "\\", "/", context.temp_allocator)
			rel := norm_resolved
			prefix := fmt.tprintf("%s/", norm_root)
			if strings.has_prefix(norm_resolved, prefix) do rel = norm_resolved[len(prefix):]
			if allow_wait && (rel == "wait" || (allow_wait_sub && strings.has_prefix(rel, "wait/"))) do continue
			if allow_pty_sub && (rel == "pty" || strings.has_prefix(rel, "pty/")) do continue
		}
		append(bad, fmt.tprintf("%s: %s", fullpath, l))
	}
}

@(test)
test_package_imports_only_base_core_and_wait :: proc(t: ^testing.T) {
	pty_root, _ := filepath.clean(#directory + "/..", context.temp_allocator)
	packages_root, _ := filepath.clean(#directory + "/../..", context.temp_allocator)
	bad := make([dynamic]string, context.temp_allocator)

	// Top-level packages/pty/*.odin: only base:, core:, and packages/wait.
	top_entries, err := os.read_all_directory_by_path(pty_root, context.temp_allocator)
	if !testing.expectf(t, err == nil, "cannot read %s (%v)", pty_root, err) do return
	for e in top_entries {
		if e.type != .Regular || !strings.has_suffix(e.name, ".odin") do continue
		_check_imports_in_file(packages_root, e.fullpath, true, false, false, &bad)
	}

	// packages/pty/driver/** (I24): never packages/ipc or src/**; only base:, core:, wait, pty.
	// Driver test files may also import wait/driver/host to run real-OS contract tests.
	driver_dir := fmt.tprintf("%s/driver", pty_root)
	if os.is_dir(driver_dir) {
		driver_files := make([dynamic]string, context.temp_allocator)
		_collect_odin_files(driver_dir, &driver_files)
		for f in driver_files {
			norm_f, _ := strings.replace_all(f, "\\", "/", context.temp_allocator)
			is_test := strings.has_suffix(norm_f, "_test.odin") || strings.contains(norm_f, "/tests/")
			_check_imports_in_file(packages_root, f, true, is_test, true, &bad)
		}
	}

	for b in bad do testing.expectf(t, false, "packages/pty forbidden import: %s", b)
}

// P6 (Term core Spec v0, tab pty): the package and its drivers hold no policy
// about whose environment a program gets, so their source names no Term
// variable (TERM_*) and no coding-agent marker; those belong to the holder.
@(private = "file")
POLICY_NAMES :: [?]string{"TERM_", "CLAUDE", "CODEX", "OPENCODE", "AI_AGENT"}

@(test)
test_P6_package_names_no_term_or_agent_variable :: proc(t: ^testing.T) {
	pty_root, _ := filepath.clean(#directory + "/..", context.temp_allocator)
	files := make([dynamic]string, context.temp_allocator)
	_collect_odin_files(pty_root, &files, skip_tests = true)
	defer free_all(context.temp_allocator)
	names := POLICY_NAMES
	for f in files {
		data, read_err := os.read_entire_file_from_path(f, context.temp_allocator)
		if !testing.expectf(t, read_err == nil, "%s: cannot read (%v)", f, read_err) do continue
		for name in names do testing.expectf(t, !strings.contains(string(data), name), "%s names %s: that policy is the holder's", f, name)
	}
}
