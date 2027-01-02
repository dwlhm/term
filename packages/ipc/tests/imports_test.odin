package ipc_tests

// P38: the IPC package depends on base: and core: only, besides its own
// field codec (codec/, pure: base: and core: alone), and so does its echo
// example (plus the package itself, "../"). Linking a system library with
// `foreign import "system:…"` is the OS, not a package, and is allowed.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

@(private = "file")
_bad_imports :: proc(dir: string, allowed_extra: ..string) -> (bad: [dynamic]string) {
	bad.allocator = context.temp_allocator
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		append(&bad, fmt.tprintf("%s: cannot read (%v)", dir, err))
		return
	}
	for e in entries {
		if !strings.has_suffix(e.name, ".odin") do continue
		data, read_err := os.read_entire_file_from_path(e.fullpath, context.temp_allocator)
		if read_err != nil do continue
		text := string(data)
		for line in strings.split_lines_iterator(&text) {
			l := strings.trim_space(line)
			open, close := strings.index_byte(l, '"'), strings.last_index_byte(l, '"')
			if !strings.has_prefix(l, "import ") || open < 0 || close <= open do continue
			path := l[open + 1:close]
			if strings.has_prefix(path, "base:") || strings.has_prefix(path, "core:") || slice.contains(allowed_extra, path) do continue
			append(&bad, fmt.tprintf("%s: %s", e.name, l))
		}
	}
	return
}

@(test)
test_P38_package_and_example_import_only_base_and_core :: proc(t: ^testing.T) {
	for bad in _bad_imports(#directory + "/..", "codec", "../wait") do testing.expectf(t, false, "packages/ipc imports %s", bad)
	for bad in _bad_imports(#directory + "/../codec") do testing.expectf(t, false, "packages/ipc/codec imports %s", bad)
	for bad in _bad_imports(#directory + "/../example", "../", "../codec", "../../wait", "../../wait/driver/host") do testing.expectf(t, false, "the example imports %s", bad)
}

// The codec is pure: a message package encodes with it and never pulls in
// sockets, files, clocks or threads.
@(private = "file")
CODEC_FORBIDDEN :: [?]string{`"core:os`, `"core:sys/`, `"core:net`, `"core:time`, `"core:thread`, `"core:sync`}

@(test)
test_codec_has_no_io :: proc(t: ^testing.T) {
	entries, err := os.read_all_directory_by_path(#directory + "/../codec", context.temp_allocator)
	if !testing.expectf(t, err == nil, "cannot read packages/ipc/codec (%v)", err) do return
	for e in entries {
		if !strings.has_suffix(e.name, ".odin") do continue
		data, read_err := os.read_entire_file_from_path(e.fullpath, context.temp_allocator)
		if !testing.expectf(t, read_err == nil, "%s: cannot read (%v)", e.name, read_err) do continue
		text := string(data)
		for line in strings.split_lines_iterator(&text) {
			l := strings.trim_space(line)
			if !strings.has_prefix(l, "import ") do continue
			for f in CODEC_FORBIDDEN do testing.expectf(t, !strings.contains(l, f), "packages/ipc/codec does I/O: %s: %s", e.name, l)
		}
	}
}
