package cli

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"

import "../testenv"

// `termctl skill setup` links ~/.local/bin/{term,termd,termctl}. Each is its
// own binary since the build split: none may point at the one that runs.
@(test)
test_skill_links_never_point_at_the_running_binary :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "skill-links")
	defer testenv.restore(&e)
	old_home, had_home := os.lookup_env("HOME", context.temp_allocator)
	defer if had_home do os.set_env("HOME", old_home); else do os.unset_env("HOME")
	os.set_env("HOME", e.base)

	testing.expect(t, os.make_directory_all(fmt.tprintf("%s/.local/bin", e.base)) == nil, "~/.local/bin")
	_ensure_local_bin_symlink(e.base)
	exe, _ := os.get_executable_path(context.temp_allocator)
	self, _ := os.get_absolute_path(exe, context.temp_allocator)
	self_real := _real(self)
	for name in BIN_NAMES {
		link := fmt.tprintf("%s/.local/bin/%s", e.base, name)
		testing.expectf(t, !os.exists(link) || _real(link) != self_real, "~/.local/bin/%s points at the running binary %s", name, self_real)
	}
}

@(private = "file")
_real :: proc(path: string) -> string {
	buf: [4096]u8
	r := posix.realpath(strings.clone_to_cstring(path, context.temp_allocator), raw_data(buf[:]))
	return strings.clone_from_cstring(r, context.temp_allocator) if r != nil else path
}
