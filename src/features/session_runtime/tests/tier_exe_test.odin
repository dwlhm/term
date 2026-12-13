package feature_session_runtime_tests

// tier_exe_of: which file runs a tier. The OS names a process after the file
// it executed (not argv[0], not a symlink), so a tier runs from its helper.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import proto "../"

@(private = "file")
tier_dir_counter: int

// real_dir creates a fresh dir under $TMPDIR and returns its resolved path.
@(private = "file")
real_dir :: proc(t: ^testing.T) -> string {
	tmp := os.get_env("TMPDIR", context.temp_allocator)
	if len(tmp) == 0 do tmp = "/tmp"
	cnt := sync.atomic_add(&tier_dir_counter, 1)
	path := fmt.tprintf("%s/tiex-%d-%d", strings.trim_right(tmp, "/"), int(posix.getpid()), cnt)
	if os.make_directory(path, os.Permissions{.Read_User, .Write_User, .Execute_User}) != os.ERROR_NONE {
		testing.fail_now(t, "cannot create test dir")
	}
	buf: [1024]u8
	r := posix.realpath(strings.clone_to_cstring(path, context.temp_allocator), raw_data(buf[:]))
	if r == nil do testing.fail_now(t, "cannot resolve test dir")
	return strings.clone(string(r), context.temp_allocator)
}

@(private = "file")
make_exe :: proc(t: ^testing.T, path: string, mode := posix.mode_t{.IRUSR, .IWUSR, .IXUSR}) {
	if !os.exists(path[:strings.last_index_byte(path, '/')]) && os.make_directory_all(path[:strings.last_index_byte(path, '/')]) != os.ERROR_NONE {
		testing.fail_now(t, "cannot create dir")
	}
	empty: []u8
	if os.write_entire_file(path, empty) != nil do testing.fail_now(t, "cannot write file")
	testing.expect_value(t, posix.chmod(strings.clone_to_cstring(path, context.temp_allocator), mode), posix.result.OK)
}

// resolve: as a binary that dispatches tiers itself (termd).
@(private = "file")
resolve :: proc(exe, argv0: string, self_dispatches := true) -> string {
	buf: [1024]u8
	return strings.clone(proto.tier_exe_of(buf[:], exe, argv0, self_dispatches), context.temp_allocator)
}

@test
test_tier_helper_names :: proc(t: ^testing.T) {
	testing.expect_value(t, proto.tier_helper_name(proto.TIER_CORE_ARGV0), "term-core")
	testing.expect_value(t, proto.tier_helper_name(proto.TIER_HOLDER_ARGV0), "term-holder")
	testing.expect_value(t, proto.tier_helper_name(proto.TIER_HISTORY_ARGV0), "term-history")
	testing.expect_value(t, proto.tier_helper_name("term"), "")
}

@test
test_tier_exe_takes_sibling_helper :: proc(t: ^testing.T) {
	d := real_dir(t)
	defer os.remove_all(d)
	make_exe(t, fmt.tprintf("%s/bin/term", d))
	make_exe(t, fmt.tprintf("%s/bin/term-core", d))
	make_exe(t, fmt.tprintf("%s/bin/term-holder", d))
	exe := fmt.tprintf("%s/bin/term", d)
	testing.expect_value(t, resolve(exe, proto.TIER_CORE_ARGV0), fmt.tprintf("%s/bin/term-core", d))
	testing.expect_value(t, resolve(exe, proto.TIER_HOLDER_ARGV0), fmt.tprintf("%s/bin/term-holder", d))
	// A tier run from a helper finds its sibling helpers too.
	testing.expect_value(t, resolve(fmt.tprintf("%s/bin/term-core", d), proto.TIER_HOLDER_ARGV0), fmt.tprintf("%s/bin/term-holder", d))
	// No helper for history: the binary itself.
	testing.expect_value(t, resolve(exe, proto.TIER_HISTORY_ARGV0), exe)
}

@test
test_tier_exe_takes_bundle_helper :: proc(t: ^testing.T) {
	d := real_dir(t)
	defer os.remove_all(d)
	make_exe(t, fmt.tprintf("%s/T.app/Contents/MacOS/term", d))
	make_exe(t, fmt.tprintf("%s/T.app/Contents/Helpers/term-core", d))
	got := resolve(fmt.tprintf("%s/T.app/Contents/MacOS/term", d), proto.TIER_CORE_ARGV0)
	testing.expect_value(t, got, fmt.tprintf("%s/T.app/Contents/MacOS/../Helpers/term-core", d))
}

@test
test_tier_exe_follows_symlink :: proc(t: ^testing.T) {
	// ~/.local/bin/term -> Term.app/Contents/MacOS/term: helpers live beside the target.
	d := real_dir(t)
	defer os.remove_all(d)
	make_exe(t, fmt.tprintf("%s/bin/term", d))
	make_exe(t, fmt.tprintf("%s/bin/term-core", d))
	os.make_directory(fmt.tprintf("%s/link", d))
	link := fmt.tprintf("%s/link/term", d)
	testing.expect_value(t, posix.symlink(strings.clone_to_cstring(fmt.tprintf("%s/bin/term", d), context.temp_allocator), strings.clone_to_cstring(link, context.temp_allocator)), posix.result.OK)
	testing.expect_value(t, resolve(link, proto.TIER_CORE_ARGV0), fmt.tprintf("%s/bin/term-core", d))
	testing.expect_value(t, resolve(link, "other"), fmt.tprintf("%s/bin/term", d))
}

@test
test_tier_exe_skips_non_executable_helper :: proc(t: ^testing.T) {
	d := real_dir(t)
	defer os.remove_all(d)
	make_exe(t, fmt.tprintf("%s/bin/term", d))
	make_exe(t, fmt.tprintf("%s/bin/term-core", d), {.IRUSR, .IWUSR})
	testing.expect_value(t, resolve(fmt.tprintf("%s/bin/term", d), proto.TIER_CORE_ARGV0), fmt.tprintf("%s/bin/term", d))
}

@test
test_tier_exe_unknown_exe :: proc(t: ^testing.T) {
	testing.expect_value(t, resolve("", proto.TIER_CORE_ARGV0), "")
}

// termctl, term and test binaries do not dispatch tiers: they start a tier
// from its helper (a copy of termd) and never run themselves as one.
@test
test_tier_exe_non_dispatcher_takes_only_a_helper :: proc(t: ^testing.T) {
	d := real_dir(t)
	defer os.remove_all(d)
	make_exe(t, fmt.tprintf("%s/bin/termctl", d))
	make_exe(t, fmt.tprintf("%s/bin/term-core", d))
	exe := fmt.tprintf("%s/bin/termctl", d)
	testing.expect_value(t, resolve(exe, proto.TIER_CORE_ARGV0, self_dispatches = false), fmt.tprintf("%s/bin/term-core", d))
	testing.expect_value(t, resolve(exe, proto.TIER_HISTORY_ARGV0, self_dispatches = false), "")
}

@test
test_tier_exe_takes_libexec_helper :: proc(t: ^testing.T) {
	d := real_dir(t)
	defer os.remove_all(d)
	make_exe(t, fmt.tprintf("%s/bin/termctl", d))
	make_exe(t, fmt.tprintf("%s/libexec/term/term-core", d))
	make_exe(t, fmt.tprintf("%s/libexec/term-holder", d))
	exe := fmt.tprintf("%s/bin/termctl", d)
	testing.expect_value(t, resolve(exe, proto.TIER_CORE_ARGV0, self_dispatches = false), fmt.tprintf("%s/bin/../libexec/term/term-core", d))
	testing.expect_value(t, resolve(exe, proto.TIER_HOLDER_ARGV0, self_dispatches = false), fmt.tprintf("%s/bin/../libexec/term-holder", d))
}
