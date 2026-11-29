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
}

@(private = "file")
Allowed_Import :: struct {
	file:   string,
	target: string,
}

@(private = "file")
LAYER_RULES := [?]Layer_Rule{
	{"src/platform", "src/features", "src/platform/** must not import src/features/**"},
	{"src/core/terminal", "src/app", "src/core/terminal/** must not import src/app/**"},
	{"packages", "src", "packages/** must not import src/**"},
}

@(private = "file")
ALLOWED_IMPORTS := [?]Allowed_Import{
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
	{"packages/state_sync/build/build.odin", "src/core/terminal"},
	{"packages/state_sync/build/build.odin", "src/core/terminal/extension"},
	{"packages/state_sync/build/build.odin", "src/core/terminal/grid"},
	{"packages/state_sync/build/build.odin", "src/core/terminal/input_encode"},
	{"packages/state_sync/build/history.odin", "src/core/terminal"},
	{"packages/state_sync/build/history.odin", "src/core/terminal/grid"},
	{"packages/state_sync/build/images.odin", "src/core/terminal"},
	{"packages/state_sync/build/images.odin", "src/core/terminal/extension"},
	{"packages/state_sync/build/placeholders.odin", "src/core/terminal"},
	{"packages/state_sync/build/placeholders.odin", "src/core/terminal/extension"},
	{"packages/state_sync/build/placeholders.odin", "src/core/terminal/grid"},
	{"packages/state_sync/build/rows.odin", "src/core/terminal"},
	{"packages/state_sync/build/rows.odin", "src/core/terminal/cell"},
	{"packages/state_sync/build/rows.odin", "src/core/terminal/extension"},
	{"packages/state_sync/build/rows.odin", "src/core/terminal/grid"},
	{"packages/state_sync/build/surfaces.odin", "src/core/terminal"},
	{"packages/state_sync/cells/cells.odin", "src/core/terminal"},
	{"packages/state_sync/cells/cells.odin", "src/core/terminal/cell"},
	{"packages/state_sync/cells/cells.odin", "src/core/terminal/damage"},
	{"packages/state_sync/cells/cells.odin", "src/core/terminal/egc"},
	{"packages/state_sync/cells/cells.odin", "src/core/terminal/extension"},
	{"packages/state_sync/cells/cells.odin", "src/core/terminal/grid"},
	{"packages/state_sync/cells/cells.odin", "src/core/unicode_width"},
	{"packages/state_sync/cells/history.odin", "src/core/terminal/cell"},
	{"packages/state_sync/cells/history.odin", "src/core/terminal/grid"},
	{"packages/state_sync/cells/images.odin", "src/core/terminal"},
	{"packages/state_sync/cells/images.odin", "src/core/terminal/extension"},
	{"packages/state_sync/contract.odin", "src/core/terminal/input_encode"},
	{"packages/state_sync/frame.odin", "src/core/terminal/cell"},
	{"packages/state_sync/frame.odin", "src/core/terminal/parser"},
	{"packages/state_sync/objects.odin", "src/core/terminal/input_encode"},
	{"packages/state_sync/tests/cells_history_test.odin", "src/core/terminal"},
	{"packages/state_sync/tests/cells_history_test.odin", "src/core/terminal/grid"},
	{"packages/state_sync/tests/cells_images_test.odin", "src/core/terminal"},
	{"packages/state_sync/tests/cells_images_test.odin", "src/core/terminal/extension"},
	{"packages/state_sync/tests/cells_test.odin", "src/core/terminal"},
	{"packages/state_sync/tests/cells_test.odin", "src/core/terminal/extension"},
	{"packages/state_sync/tests/cells_test.odin", "src/core/terminal/grid"},
	{"packages/state_sync/tests/frame_support.odin", "src/core/terminal"},
	{"packages/state_sync/tests/frame_test.odin", "src/core/terminal"},
	{"packages/state_sync/tests/images_test.odin", "src/core/terminal"},
	{"packages/state_sync/tests/images_test.odin", "src/core/terminal/extension"},
	{"packages/state_sync/tests/input_golden.odin", "src/core/terminal"},
	{"packages/state_sync/tests/input_golden.odin", "src/core/terminal/input_encode"},
	{"packages/state_sync/tests/input_golden.odin", "src/core/terminal/parser"},
	{"packages/state_sync/tests/input_golden.odin", "src/features/session_core"},
	{"packages/state_sync/tests/input_keys.odin", "src/core/terminal"},
	{"packages/state_sync/tests/input_keys.odin", "src/core/terminal/input_encode"},
	{"packages/state_sync/tests/input_keys.odin", "src/features/session_core"},
	{"packages/state_sync/tests/input_snapshot.odin", "src/features/session_proto"},
	{"packages/state_sync/tests/input_support.odin", "src/core/terminal"},
	{"packages/state_sync/tests/input_support.odin", "src/core/terminal/input_encode"},
	{"packages/state_sync/tests/input_support.odin", "src/core/terminal/parser"},
	{"packages/state_sync/tests/input_test.odin", "src/core/terminal"},
	{"packages/state_sync/tests/input_test.odin", "src/core/terminal/input_encode"},
	{"packages/state_sync/tests/input_test.odin", "src/features/session_core"},
	{"packages/state_sync/tests/input_test.odin", "src/features/session_core/tests"},
	{"packages/state_sync/tests/mirror_test.odin", "src/core/terminal"},
	{"packages/state_sync/tests/mirror_test.odin", "src/core/terminal/cell"},
	{"packages/state_sync/tests/rig.odin", "src/core/terminal"},
	{"packages/state_sync/tests/sanitize_test.odin", "src/core/terminal"},
	{"packages/state_sync/tests/sanitize_test.odin", "src/features/session_core"},
	{"packages/state_sync/tests/sync_attach_test.odin", "src/core/terminal"},
	{"packages/state_sync/tests/sync_attach_test.odin", "src/core/terminal/grid"},
	{"packages/state_sync/tests/sync_attach_test.odin", "src/core/terminal/input_encode"},
	{"packages/state_sync/tests/sync_attach_test.odin", "src/features/session"},
	{"packages/state_sync/tests/sync_attach_test.odin", "src/features/session_core/tests"},
	{"packages/state_sync/tests/sync_attach_test.odin", "src/features/session_proto"},
	{"packages/state_sync/tests/sync_attach_test.odin", "src/platform/ipc"},
	{"packages/state_sync/tests/vt_test.odin", "src/core/terminal"},
	{"packages/state_sync/tests/wire_test.odin", "src/core/terminal/input_encode"},
	{"packages/state_sync/vt/sgr.odin", "src/core/terminal/cell"},
	{"packages/state_sync/vt/vt.odin", "src/core/terminal/parser"},
	{"packages/state_sync/wire/frame_dec.odin", "src/core/terminal/cell"},
	{"packages/state_sync/wire/frame_dec.odin", "src/core/terminal/parser"},
	{"packages/state_sync/wire/frame_dec.odin", "src/platform/ipc"},
	{"packages/state_sync/wire/input.odin", "src/core/terminal/input_encode"},
	{"packages/state_sync/wire/input.odin", "src/platform/ipc"},
	{"packages/state_sync/wire/pixels.odin", "src/platform/ipc"},
	{"packages/state_sync/wire/writer.odin", "src/platform/ipc"},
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
