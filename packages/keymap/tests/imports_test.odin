package keymap_tests

import "core:os"
import "core:strings"
import "core:testing"

// packages/keymap may import only Odin's core: and base: packages (never
// vendor:, src/, or other packages/). Test files under packages/keymap/tests
// may also import "..".
@(test)
imports_stay_inside_the_library :: proc(t: ^testing.T) {
	root, _ := os.split_path(strings.trim_right(#directory, "/"))
	files: [dynamic]string
	files.allocator = context.temp_allocator
	collect_odin_files(root, &files)
	testing.expect(t, len(files) >= 4, "expected keymap source files")
	for path in files {
		if strings.contains(path, "/examples/") do continue
		data, err := os.read_entire_file(path, context.temp_allocator)
		if err != nil do continue
		is_test_or_bench := strings.contains(path, "/tests/") || strings.contains(path, "/bench/")
		src := string(data)
		for line in strings.split_lines_iterator(&src) {
			l := strings.trim_space(line)
			if !strings.has_prefix(l, "import ") do continue
			q := strings.index_byte(l, '"')
			if q < 0 do continue
			target := l[q + 1:]
			end_q := strings.index_byte(target, '"')
			if end_q < 0 do continue
			target = target[:end_q]

			ok := strings.has_prefix(target, "core:") || strings.has_prefix(target, "base:")
			if is_test_or_bench && strings.has_prefix(target, "..") {
				ok = true
			}
			if strings.contains(target, "src/") || strings.contains(target, "packages/") || strings.has_prefix(target, "vendor:") {
				ok = false
			}
			testing.expectf(t, ok, "%s imports forbidden target %q", path, target)
		}
	}
}

@(private = "file")
collect_odin_files :: proc(dir: string, out: ^[dynamic]string) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for e in entries {
		if e.type == .Directory {
			collect_odin_files(e.fullpath, out)
		} else if strings.has_suffix(e.name, ".odin") {
			append(out, e.fullpath)
		}
	}
}
