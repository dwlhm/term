package layer_boundary_tests

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(private = "file")
Layer_Rule :: struct {
	source_dir:       string,
	forbidden_prefix: string,
	label:            string,
	skip_tests:       bool, // its tests/ may cross (integration tests play the other side)
}

@(private = "file")
Allowed_Import :: struct {
	file:   string,
	target: string,
}

@(private = "file")
LAYER_RULES := [?]Layer_Rule{
	{"src/platform", "src/features", "src/platform/** must not import src/features/**", false},
	{"packages/vt", "packages/ui", "packages/vt/** must not import packages/ui/** (core spec V3)", false},
	{"packages", "src", "packages/** must not import src/**", false},
	{"src/features/session_core", "src/features/session", "the session core keeps its sessions in packages/headless, not the viewer's src/features/session", true},
}

@(private = "file")
TESTS_DIR :: "tests"

@(private = "file")
ALLOWED_IMPORTS := [?]Allowed_Import{
	{"packages/composer/bench/main.odin", "src/core/render/atlas"},
	{"packages/composer/bench/main.odin", "src/core/render/contract"},
	{"packages/composer/blit/blit.odin", "src/core/render/contract"},
	{"packages/composer/chrome_gpu/batch/batch.odin", "src/core/render/contract"},
	{"packages/composer/chrome_gpu/chrome_renderer.odin", "src/core/render/atlas"},
	{"packages/composer/chrome_gpu/chrome_renderer.odin", "src/core/render/contract"},
	{"packages/composer/chrome_gpu/chrome_renderer_encode.odin", "src/core/render/atlas"},
	{"packages/composer/chrome_gpu/chrome_renderer_encode.odin", "src/core/render/contract"},
	{"packages/composer/chrome_gpu/sdf/sdf.odin", "src/core/render/contract"},
	{"packages/composer/chrome_gpu/surface/surface.odin", "src/core/render/contract"},
	{"packages/composer/frame/frame.odin", "src/core/render/contract"},
	{"packages/composer/layer/layer_pool.odin", "src/core/render/contract"},
	{"packages/composer/layer/layer_resources.odin", "src/core/render/contract"},
	{"packages/composer/pipeline/pipeline.odin", "src/core/render/contract"},
	{"packages/composer/tests/app_pool_test.odin", "src/core/render/contract"},
	{"packages/composer/tests/composer_test.odin", "src/core/render/contract"},
	{"packages/composer/tests/frame_test.odin", "src/core/render/contract"},
	{"packages/composer/types.odin", "src/core/render/contract"},
	{"packages/state_sync/tests/input_test.odin", "src/features/session_core/tests"},
	{"packages/state_sync/tests/sync_attach_test.odin", "src/features/session"},
	{"packages/state_sync/tests/sync_attach_test.odin", "src/features/session_core/tests"},
}

@(private = "file")
_extract_import_path :: proc(line: string) -> (string, bool) {
	l := strings.trim_space(line)
	if !strings.has_prefix(l, "import ") && !strings.has_prefix(l, "import\t") do return "", false
	open := strings.index_byte(l, '"')
	if open < 0 do return "", false
	rest := l[open + 1:]
	close := strings.index_byte(rest, '"')
	if close <= 0 do return "", false
	return rest[:close], true
}

@(private = "file")
_rel_from_root :: proc(repo_root, fullpath: string) -> string {
	prefix := fmt.tprintf("%s/", repo_root)
	if strings.has_prefix(fullpath, prefix) do return fullpath[len(prefix):]
	return fullpath
}

@(private = "file")
_matches_prefix :: proc(path, prefix: string) -> bool {
	return path == prefix || strings.has_prefix(path, fmt.tprintf("%s/", prefix))
}

@(private = "file")
_find_allowed :: proc(file, target: string) -> int {
	for entry, idx in ALLOWED_IMPORTS {
		if entry.file == file && entry.target == target do return idx
	}
	return -1
}

@(private = "file")
_check_file :: proc(
	t: ^testing.T,
	repo_root, fullpath: string,
	rule: Layer_Rule,
	seen: []bool,
) {
	data, read_err := os.read_entire_file_from_path(fullpath, context.temp_allocator)
	if read_err != nil {
		testing.expectf(t, false, "failed to read %s (%v)", fullpath, read_err)
		return
	}
	rel_file := _rel_from_root(repo_root, fullpath)
	file_dir := filepath.dir(fullpath)
	text := string(data)
	line_no := 0
	for line in strings.split_lines_iterator(&text) {
		line_no += 1
		raw, ok := _extract_import_path(line)
		if !ok || strings.contains_rune(raw, ':') do continue
		resolved, _ := filepath.clean(fmt.tprintf("%s/%s", file_dir, raw), context.temp_allocator)
		target := _rel_from_root(repo_root, resolved)
		if !_matches_prefix(target, rule.forbidden_prefix) do continue
		idx := _find_allowed(rel_file, target)
		if idx >= 0 {
			seen[idx] = true
			continue
		}
		testing.expectf(t, false, "%s:%d: forbidden import %q -> %s (%s)", rel_file, line_no, raw, target, rule.label)
	}
}

@(private = "file")
_walk_dir :: proc(
	t: ^testing.T,
	repo_root, dir: string,
	rule: Layer_Rule,
	seen: []bool,
) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "failed to read directory %s (%v)", dir, err)
		return
	}
	for e in entries {
		if e.type == .Directory {
			if rule.skip_tests && e.name == TESTS_DIR do continue
			_walk_dir(t, repo_root, e.fullpath, rule, seen)
			continue
		}
		if e.type != .Regular || !strings.has_suffix(e.name, ".odin") do continue
		_check_file(t, repo_root, e.fullpath, rule, seen)
	}
}

@(test)
test_layer_import_boundaries :: proc(t: ^testing.T) {
	repo_root, _ := filepath.clean(#directory + "/../..", context.temp_allocator)
	seen: [len(ALLOWED_IMPORTS)]bool

	for rule in LAYER_RULES {
		start_dir, _ := filepath.clean(fmt.tprintf("%s/%s", repo_root, rule.source_dir), context.temp_allocator)
		_walk_dir(t, repo_root, start_dir, rule, seen[:])
	}

	for entry, idx in ALLOWED_IMPORTS {
		testing.expectf(
			t,
			seen[idx],
			"stale allowlist entry (no longer occurs, remove it): %s -> %s",
			entry.file,
			entry.target,
		)
	}
}

// docs/SPEC.md §1.3: termd and termctl build and run without a GUI library.
// Every package they reach, transitively, is checked (test files are not
// linked, so they are skipped).
@(private = "file")
HEADLESS_ROOTS := [?]string{"src/cmd/termd", "src/cmd/termctl"}

@(private = "file")
HEADLESS_FORBIDDEN_DIRS := [?]string{
	"src/app/term",
	"src/core/render",
	"src/platform/clipboard",
	"src/platform/font",
	"src/platform/gpu",
	"src/platform/window",
	"packages/composer",
	"packages/gui",
	"packages/ui",
}

@(private = "file")
HEADLESS_FORBIDDEN_COLLECTIONS := [?]string{"vendor:glfw", "vendor:sdl2", "vendor:sdl3", "vendor:wgpu"}

// _package_imports: the imports of one package dir's non-test files, each
// with the file that names it (repo-relative).
@(private = "file")
_package_imports :: proc(t: ^testing.T, repo_root, dir: string) -> (raws, files: [dynamic]string) {
	raws = make([dynamic]string, context.temp_allocator)
	files = make([dynamic]string, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "failed to read directory %s (%v)", dir, err)
		return
	}
	for e in entries {
		if e.type != .Regular || !strings.has_suffix(e.name, ".odin") || strings.has_suffix(e.name, "_test.odin") do continue
		data, read_err := os.read_entire_file_from_path(e.fullpath, context.temp_allocator)
		if read_err != nil {
			testing.expectf(t, false, "failed to read %s (%v)", e.fullpath, read_err)
			continue
		}
		text := string(data)
		for line in strings.split_lines_iterator(&text) {
			raw, ok := _extract_import_path(line)
			if !ok do continue
			append(&raws, raw)
			append(&files, _rel_from_root(repo_root, e.fullpath))
		}
	}
	return
}

@(test)
test_headless_binaries_reach_no_gui :: proc(t: ^testing.T) {
	repo_root, _ := filepath.clean(#directory + "/../..", context.temp_allocator)
	for root in HEADLESS_ROOTS {
		seen := make(map[string]bool, allocator = context.temp_allocator)
		queue := make([dynamic]string, context.temp_allocator)
		append(&queue, root)
		seen[root] = true
		for len(queue) > 0 {
			pkg := pop_front(&queue)
			raws, files := _package_imports(t, repo_root, fmt.tprintf("%s/%s", repo_root, pkg))
			for raw, i in raws {
				if strings.contains_rune(raw, ':') {
					for c in HEADLESS_FORBIDDEN_COLLECTIONS {
						testing.expectf(t, !_matches_prefix(raw, c), "%s reaches GUI library %q via %s", root, raw, files[i])
					}
					continue
				}
				resolved, _ := filepath.clean(fmt.tprintf("%s/%s/%s", repo_root, pkg, raw), context.temp_allocator)
				target := _rel_from_root(repo_root, resolved)
				for dir in HEADLESS_FORBIDDEN_DIRS {
					testing.expectf(t, !_matches_prefix(target, dir), "%s reaches GUI package %s via %s", root, target, files[i])
				}
				if target in seen do continue
				seen[target] = true
				append(&queue, target)
			}
		}
	}
}
