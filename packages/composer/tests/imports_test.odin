package composer_tests

// Boundary guard verifying packages/composer (and all its subpackages) only
// imports base:, core:, internal packages/composer/* subpackages, packages/ui/*,
// and src/core/render/atlas (src/tests/layer_boundary_test.odin names the files that may).
// NEVER src/app/, src/features/, packages/vt/, or vendor:*, except vendor:wgpu and
// vendor:sdl3 in backend/wgpu.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(private = "file")
WGPU_BACKEND_DIR :: "/backend/wgpu"

@(private = "file")
WGPU_BACKEND_VENDOR := [?]string{"vendor:wgpu", "vendor:sdl3"}

@(private = "file")
_is_allowed_import :: proc(dir, path, repo_root: string) -> bool {
	if strings.has_prefix(path, "base:") || strings.has_prefix(path, "core:") {
		return true
	}
	if strings.contains_rune(path, ':') {
		// Reject vendor:*, system:*, or unknown collection prefixes.
		if dir != fmt.tprintf("%s/packages/composer%s", repo_root, WGPU_BACKEND_DIR) do return false
		for lib in WGPU_BACKEND_VENDOR {
			if path == lib || strings.has_prefix(path, fmt.tprintf("%s/", lib)) do return true
		}
		return false
	}

	joined := fmt.tprintf("%s/%s", dir, path)
	resolved, _ := filepath.clean(joined, context.temp_allocator)

	composer_root, _ := filepath.clean(fmt.tprintf("%s/packages/composer", repo_root), context.temp_allocator)
	ui_root, _ := filepath.clean(fmt.tprintf("%s/packages/ui", repo_root), context.temp_allocator)
	gui_root, _ := filepath.clean(fmt.tprintf("%s/packages/gui", repo_root), context.temp_allocator)
	text_core_root, _ := filepath.clean(fmt.tprintf("%s/packages/text/core", repo_root), context.temp_allocator)
	atlas_path, _ := filepath.clean(fmt.tprintf("%s/src/core/render/atlas", repo_root), context.temp_allocator)

	if resolved == composer_root || strings.has_prefix(resolved, fmt.tprintf("%s/", composer_root)) {
		return true
	}
	if resolved == ui_root || strings.has_prefix(resolved, fmt.tprintf("%s/", ui_root)) {
		return true
	}
	if resolved == gui_root || strings.has_prefix(resolved, fmt.tprintf("%s/", gui_root)) {
		return true
	}
	if resolved == text_core_root || strings.has_prefix(resolved, fmt.tprintf("%s/", text_core_root)) {
		return true
	}
	return resolved == atlas_path
}

@(private = "file")
_bad_imports :: proc(dir, repo_root: string) -> (bad: [dynamic]string) {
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
			if !strings.has_prefix(l, "import ") do continue
			open, close := strings.index_byte(l, '"'), strings.last_index_byte(l, '"')
			if open < 0 || close <= open do continue
			path := l[open + 1:close]
			if _is_allowed_import(dir, path, repo_root) do continue
			append(&bad, fmt.tprintf("%s: %s", e.name, l))
		}
	}
	return
}

@(test)
test_composer_package_import_boundaries :: proc(t: ^testing.T) {
	composer_root, _ := filepath.clean(#directory + "/..", context.temp_allocator)
	repo_root, _ := filepath.clean(#directory + "/../../..", context.temp_allocator)

	subdirs := [?]string{
		"",
		"/layer",
		"/blit",
		"/pipeline",
		"/scheduler",
		"/transition",
		"/frame",
		"/backend",
		WGPU_BACKEND_DIR,
		"/cmd",
		"/cmd/prim",
		"/cmd/quad",
		"/cmd/shadow",
		"/cmd/image",
		"/cmd/sprite",
		"/cmd/batch",
		"/cmd/sdf",
		"/cmd/surface",
		"/bench",
	}

	for sub in subdirs {
		dir := fmt.tprintf("%s%s", composer_root, sub)
		for bad in _bad_imports(dir, repo_root) {
			testing.expectf(t, false, "packages/composer%s forbidden import: %s", sub, bad)
		}
	}
}
