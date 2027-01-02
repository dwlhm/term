package layer_boundary_tests

// Guard: every binary entrypoint under src/cmd/* that transitively reaches
// packages/ipc or packages/wait must register headless platform adapters
// (import src/adapters/host/headless and call .register()).

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(private = "file")
_cmd_reaches_wait_or_ipc :: proc(repo_root, cmd_pkg: string) -> bool {
	seen := make(map[string]bool, allocator = context.temp_allocator)
	queue := make([dynamic]string, context.temp_allocator)
	append(&queue, cmd_pkg)
	seen[cmd_pkg] = true
	violations := make([dynamic]string, context.temp_allocator)

	for len(queue) > 0 {
		pkg := pop_front(&queue)
		raws, _ := _package_imports(repo_root, pkg, &violations)
		for raw in raws {
			if strings.contains_rune(raw, ':') do continue
			resolved, _ := filepath.clean(fmt.tprintf("%s/%s/%s", repo_root, pkg, raw), context.temp_allocator)
			target := _rel_from_root(repo_root, resolved)
			if _matches_prefix(target, "packages/ipc") || _matches_prefix(target, "packages/wait") {
				return true
			}
			if target in seen do continue
			seen[target] = true
			append(&queue, target)
		}
	}
	return false
}

@(private = "file")
_pkg_registers_headless :: proc(repo_root, cmd_pkg: string) -> (imports_headless, calls_register: bool) {
	dir := fmt.tprintf("%s/%s", repo_root, cmd_pkg)
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return false, false
	for e in entries {
		if e.type != .Regular || !strings.has_suffix(e.name, ".odin") || strings.has_suffix(e.name, "_test.odin") do continue
		full := fmt.tprintf("%s/%s", dir, e.name)
		data, read_err := os.read_entire_file_from_path(full, context.temp_allocator)
		if read_err != nil do continue
		text := string(data)
		scan := _scan_odin_source(text)
		for imp in scan.imports {
			if strings.contains_rune(imp.path, ':') do continue
			resolved, _ := filepath.clean(fmt.tprintf("%s/%s", dir, imp.path), context.temp_allocator)
			if _rel_from_root(repo_root, resolved) == "src/adapters/host/headless" {
				imports_headless = true
			}
		}
		if strings.contains(text, ".register()") {
			calls_register = true
		}
	}
	return
}

@(test)
test_cmd_entrypoints_register_headless_adapters :: proc(t: ^testing.T) {
	repo_root, _ := filepath.clean(#directory + "/../..", context.temp_allocator)
	cmd_dir := fmt.tprintf("%s/src/cmd", repo_root)
	entries, err := os.read_all_directory_by_path(cmd_dir, context.temp_allocator)
	if !testing.expectf(t, err == nil, "read %s (%v)", cmd_dir, err) do return

	checked := 0
	for e in entries {
		if e.type != .Directory do continue
		main_path := fmt.tprintf("%s/%s/main.odin", cmd_dir, e.name)
		if !os.is_file(main_path) do continue
		cmd_pkg := fmt.tprintf("src/cmd/%s", e.name)
		if !_cmd_reaches_wait_or_ipc(repo_root, cmd_pkg) do continue
		checked += 1
		imp_ok, call_ok := _pkg_registers_headless(repo_root, cmd_pkg)
		testing.expectf(t, imp_ok, "%s reaches ipc/wait but does not import src/adapters/host/headless", cmd_pkg)
		testing.expectf(t, call_ok, "%s reaches ipc/wait but does not call headless.register()", cmd_pkg)
	}
	testing.expectf(t, checked >= 8, "expected at least 8 session/ipc cmd entrypoints, checked %d", checked)
}
