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
	{"packages", "src", "packages/** must not import src/**", false},
	{"src/features/session_core", "src/features/session", "the session core keeps its sessions in packages/headless, not the viewer's src/features/session", true},
}

@(private = "file")
TESTS_DIR :: "tests"

@(private = "file")
ALLOWED_IMPORTS := [?]Allowed_Import{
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

// _next_load_path finds the first path a #load, #load_hash or #load_directory names in
// text; rest is what follows it.
@(private = "file")
_next_load_path :: proc(text: string) -> (path, rest: string, ok: bool) {
	start := strings.index(text, "#load")
	if start < 0 do return
	tail := text[start:]
	open := strings.index_byte(tail, '"')
	if open < 0 do return
	tail = tail[open + 1:]
	close := strings.index_byte(tail, '"')
	if close < 0 do return
	return tail[:close], tail[close + 1:], true
}

@(private = "package")
_rel_from_root :: proc(repo_root, fullpath: string) -> string {
	prefix := fmt.tprintf("%s/", repo_root)
	if strings.has_prefix(fullpath, prefix) do return fullpath[len(prefix):]
	return fullpath
}

@(private = "package")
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
		if raw, ok := _extract_import_path(line); ok && !strings.contains_rune(raw, ':') {
			_check_path(t, repo_root, rel_file, file_dir, "import", raw, line_no, rule, seen)
		}
		rest := line
		for {
			raw, tail, ok := _next_load_path(rest)
			if !ok do break
			rest = tail
			_check_path(t, repo_root, rel_file, file_dir, "#load", raw, line_no, rule, seen)
		}
	}
}

// _check_path: raw is a path as the file in file_dir writes it; kind names the statement.
@(private = "file")
_check_path :: proc(
	t: ^testing.T,
	repo_root, rel_file, file_dir, kind, raw: string,
	line_no: int,
	rule: Layer_Rule,
	seen: []bool,
) {
	resolved, _ := filepath.clean(fmt.tprintf("%s/%s", file_dir, raw), context.temp_allocator)
	target := _rel_from_root(repo_root, resolved)
	if !_matches_prefix(target, rule.forbidden_prefix) do return
	idx := _find_allowed(rel_file, target)
	if idx >= 0 {
		seen[idx] = true
		return
	}
	testing.expectf(t, false, "%s:%d: forbidden %s %q -> %s (%s)", rel_file, line_no, kind, raw, target, rule.label)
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

// docs/internal/SPEC.md §1 (Headless-First): termd and termctl build and run without a GUI library.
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
	"src/platform/window",
	"packages/composer",
	"packages/gui",
}

@(private = "file")
HEADLESS_FORBIDDEN_COLLECTIONS := [?]string{"vendor:glfw", "vendor:sdl2", "vendor:sdl3", "vendor:wgpu"}

// _is_headless_forbidden_dir checks static GUI packages and any GUI adapter dir
// (src/adapters/<os|host>/gui).
@(private = "file")
_is_headless_forbidden_dir :: proc(target: string) -> bool {
	for dir in HEADLESS_FORBIDDEN_DIRS {
		if _matches_prefix(target, dir) do return true
	}
	if strings.has_prefix(target, "src/adapters/") {
		rest := target[len("src/adapters/"):]
		slash := strings.index_byte(rest, '/')
		if slash > 0 {
			sub := rest[slash + 1:]
			if sub == "gui" || strings.has_prefix(sub, "gui/") do return true
		}
	}
	return false
}

// _package_imports: the imports of one package dir's non-test files, each
// with the file that names it (repo-relative). Reads EVERY non-test .odin file
// regardless of OS suffix or #+build tag so host/headless is verified across
// every OS target, not only the current host OS.
@(private = "package")
_package_imports :: proc(repo_root, pkg: string, violations: ^[dynamic]string) -> (raws, files: [dynamic]string) {
	raws = make([dynamic]string, context.temp_allocator)
	files = make([dynamic]string, context.temp_allocator)
	dir := fmt.tprintf("%s/%s", repo_root, pkg)
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		append(violations, fmt.tprintf("failed to read directory %s (%v)", dir, err))
		return
	}
	for e in entries {
		if e.type != .Regular || !strings.has_suffix(e.name, ".odin") || strings.has_suffix(e.name, "_test.odin") do continue
		full := fmt.tprintf("%s/%s", dir, e.name)
		data, read_err := os.read_entire_file_from_path(full, context.temp_allocator)
		if read_err != nil {
			append(violations, fmt.tprintf("failed to read %s (%v)", full, read_err))
			continue
		}
		scan := _scan_odin_source(string(data))
		rel_file := fmt.tprintf("%s/%s", pkg, e.name)
		for imp in scan.imports {
			append(&raws, imp.path)
			append(&files, rel_file)
		}
	}
	return
}

@(private = "package")
_check_headless_boundaries :: proc(repo_root: string, roots: []string) -> [dynamic]string {
	violations := make([dynamic]string, context.temp_allocator)
	for root in roots {
		seen := make(map[string]bool, allocator = context.temp_allocator)
		queue := make([dynamic]string, context.temp_allocator)
		append(&queue, root)
		seen[root] = true
		for len(queue) > 0 {
			pkg := pop_front(&queue)
			raws, files := _package_imports(repo_root, pkg, &violations)
			for raw, i in raws {
				if strings.contains_rune(raw, ':') {
					for c in HEADLESS_FORBIDDEN_COLLECTIONS {
						if _matches_prefix(raw, c) {
							append(&violations, fmt.tprintf("%s reaches GUI library %q via %s", root, raw, files[i]))
						}
					}
					continue
				}
				resolved, _ := filepath.clean(fmt.tprintf("%s/%s/%s", repo_root, pkg, raw), context.temp_allocator)
				target := _rel_from_root(repo_root, resolved)
				if _is_headless_forbidden_dir(target) {
					append(&violations, fmt.tprintf("%s reaches GUI package %s via %s", root, target, files[i]))
				}
				if target in seen do continue
				seen[target] = true
				append(&queue, target)
			}
		}
	}
	return violations
}

@(test)
test_headless_binaries_reach_no_gui :: proc(t: ^testing.T) {
	repo_root, _ := filepath.clean(#directory + "/../..", context.temp_allocator)
	roots := HEADLESS_ROOTS
	for v in _check_headless_boundaries(repo_root, roots[:]) {
		testing.expectf(t, false, "%s", v)
	}
}
