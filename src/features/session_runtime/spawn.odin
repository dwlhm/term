package feature_session_runtime

// How term's tiers start: a binary that dispatches tiers (termd) with argv[0]
// set to `libexec/term/holder`, `libexec/term/core` or `libexec/term/history`,
// detached from the caller's session, and which build is running (tiers of
// another build never adopt each other's state: old holders drain). Where a
// helper copy of termd exists (term-core, term-holder, term-history), the tier
// runs from it, so ps and Activity Monitor show the tier's name: macOS names a
// process after the file it executed, never after argv[0] or a symlink. A
// binary that does not dispatch tiers (termctl, term, a test binary) starts a
// tier only from its helper, never by running itself.

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:sys/posix"

when ODIN_OS == .Darwin {
	foreign import libc "system:System.framework"
	@(default_calling_convention = "c")
	foreign libc {
		_NSGetExecutablePath :: proc(buf: [^]u8, size: ^u32) -> c.int ---
	}
}

SPAWN_MAX_ARGS     :: 8
TIER_CORE_ARGV0    :: "libexec/term/core"
TIER_HOLDER_ARGV0  :: "libexec/term/holder"
TIER_HISTORY_ARGV0 :: "libexec/term/history"

// Build-time channel suffix ("" for release/default, "-dev" when built with DEV=1).
// Separates dev process names in Activity Monitor, default session dir, and config dir
// from an installed production Term.app.
BIN_SUFFIX          :: #config(TERM_BIN_SUFFIX, "")
APP_NAME            :: "term" + BIN_SUFFIX

// Helper file names, one per tier (see tier_exe_of).
TIER_CORE_HELPER    :: "term-core" + BIN_SUFFIX
TIER_HOLDER_HELPER  :: "term-holder" + BIN_SUFFIX
TIER_HISTORY_HELPER :: "term-history" + BIN_SUFFIX
BRIDGE_HELPER       :: "term-bridge" + BIN_SUFFIX
TERMCTL_HELPER      :: "termctl" + BIN_SUFFIX

@(private = "file")
_tier_dispatcher_registered: bool

register_tier_dispatcher :: proc() {
	sync.atomic_store(&_tier_dispatcher_registered, true)
}

tier_dispatcher_registered :: proc() -> bool {
	return sync.atomic_load(&_tier_dispatcher_registered)
}

// self_exe is the absolute path of the running binary ("" if unknown).
self_exe :: proc(buf: []u8) -> string {
	when ODIN_OS == .Darwin {
		size := u32(len(buf))
		if _NSGetExecutablePath(raw_data(buf), &size) != 0 do return ""
		n := 0
		for n < len(buf) && buf[n] != 0 do n += 1
		return string(buf[:n])
	} else {
		n := posix.readlink("/proc/self/exe", raw_data(buf), c.size_t(len(buf)))
		return string(buf[:n]) if n > 0 && int(n) < len(buf) else ""
	}
}

// tier_helper_name is the helper file of tier argv0 ("" for none).
tier_helper_name :: proc(argv0: string) -> string {
	switch argv0 {
	case TIER_CORE_ARGV0:    return TIER_CORE_HELPER
	case TIER_HOLDER_ARGV0:  return TIER_HOLDER_HELPER
	case TIER_HISTORY_ARGV0: return TIER_HISTORY_HELPER
	}
	return ""
}

// tier_exe is the file that runs tier argv0 (see tier_exe_of); "" when there
// is none or this binary's path is unknown.
tier_exe :: proc(buf: []u8, argv0: string) -> string {
	exe_buf: [1024]u8
	return tier_exe_of(buf, self_exe(exe_buf[:]), argv0, tier_dispatcher_registered())
}

// helper_exe resolves a named internal helper (e.g. "term-bridge") beside this
// binary, in Contents/Helpers/, or in libexec/term/ / libexec/; "" if absent.
helper_exe :: proc(buf: []u8, name: string) -> string {
	exe_buf: [1024]u8
	return helper_exe_of(buf, self_exe(exe_buf[:]), name)
}

// helper_exe_of resolves exe's symlinks, then looks for helper `name` beside
// it (bin/<name>), in Contents/Helpers/<name>, or in libexec/term/<name> /
// libexec/<name>.
helper_exe_of :: proc(buf: []u8, exe, name: string) -> string {
	exe_c_buf, real_buf: [4096]u8
	exe_c, ok := _cstr(exe_c_buf[:], exe)
	if !ok || exe == "" || name == "" do return ""
	real := exe
	if r := posix.realpath(exe_c, raw_data(real_buf[:])); r != nil do real = string(r)
	dir := real[:max(strings.last_index_byte(real, '/'), 0)]
	for pattern in ([?]string{"%s/%s", "%s/../Helpers/%s", "%s/../libexec/term/%s", "%s/../libexec/%s"}) {
		cand_buf: [4096]u8
		cand := fmt.bprintf(cand_buf[:], pattern, dir, name)
		if len(cand) >= len(cand_buf) - 1 do continue
		if cand_c, cok := _cstr(buf, cand); cok && posix.access(cand_c, {.X_OK}) == .OK do return string(cand_c)
	}
	return ""
}

// tier_exe_of resolves exe's symlinks, then takes the tier's helper next to
// it (bin/term-core), in the macOS bundle (Contents/MacOS/term ->
// Contents/Helpers/term-core), or in libexec (bin/termctl ->
// libexec/term/term-core or libexec/term-core); without one, the resolved exe
// itself when it dispatches tiers (self_dispatches), else "".
tier_exe_of :: proc(buf: []u8, exe, argv0: string, self_dispatches: bool) -> string {
	if name := tier_helper_name(argv0); name != "" {
		if found := helper_exe_of(buf, exe, name); found != "" do return found
	}
	if !self_dispatches || exe == "" do return ""
	exe_c_buf, real_buf: [4096]u8
	exe_c, ok := _cstr(exe_c_buf[:], exe)
	if !ok do return ""
	real := exe
	if r := posix.realpath(exe_c, raw_data(real_buf[:])); r != nil do real = string(r)
	if len(real) > len(buf) do return ""
	return string(buf[:copy(buf, real)])
}

// build_id names the running build: binary size + mtime.
build_id :: proc(buf: []u8) -> string {
	exe_buf, cbuf: [1024]u8
	cpath, ok := _cstr(cbuf[:], self_exe(exe_buf[:]))
	st: posix.stat_t
	if !ok || posix.stat(cpath, &st) != .OK do return "unknown"
	return fmt.bprintf(buf, "%x-%x", i64(st.st_size), i64(st.st_mtim.tv_sec))
}

// spawn_self starts this binary with args in a new session (double fork +
// setsid, reparented to init), stdin from /dev/null and stdout/stderr
// appended to log ("" = /dev/null). Everything the child touches between
// fork and exec is prepared up front (the caller may be multi-threaded).
spawn_self :: proc(args: []string, log: string) -> bool {
	return _spawn_self("", args, log)
}

// spawn_self_as starts tier argv0 detached from the file tier_exe names,
// with argv[0] set to argv0; false when no file runs that tier.
spawn_self_as :: proc(argv0: string, args: []string, log: string) -> bool {
	if argv0 == "" do return false
	return _spawn_self(argv0, args, log)
}

@(private = "file")
_spawn_self :: proc(argv0: string, args: []string, log: string) -> bool {
	if len(args) + 1 > SPAWN_MAX_ARGS do return false
	store: [SPAWN_MAX_ARGS][512]u8
	argv: [SPAWN_MAX_ARGS + 1]cstring
	exe_buf, exe_c_buf: [1024]u8
	exe := tier_exe(exe_buf[:], argv0) if argv0 != "" else self_exe(exe_buf[:])
	exe_c, exe_ok := _cstr(exe_c_buf[:], exe)
	if !exe_ok || exe == "" do return false
	ok: bool
	if argv[0], ok = _cstr(store[0][:], argv0 if argv0 != "" else exe); !ok do return false
	for a, i in args do if argv[i + 1], ok = _cstr(store[i + 1][:], a); !ok do return false
	log_buf: [512]u8
	log_c, log_ok := _cstr(log_buf[:], log if log != "" else "/dev/null")
	if !log_ok do return false
	pid := posix.fork()
	if pid < 0 do return false
	if pid == 0 do _detached_child(exe_c, raw_data(argv[:]), log_c)
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 && posix.errno() == .EINTR {}
	return posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 0
}

@(private = "file")
_detached_child :: proc(exe: cstring, argv: [^]cstring, log_c: cstring) -> ! {
	posix.setsid()
	grand := posix.fork()
	if grand < 0 do posix._exit(127)
	if grand != 0 do posix._exit(0)
	null_fd := posix.open("/dev/null", {.RDWR, .CLOEXEC})
	log_fd := posix.open(log_c, {.WRONLY, .CREAT, .APPEND, .CLOEXEC}, {.IRUSR, .IWUSR})
	out_fd := log_fd if log_fd >= 0 else null_fd
	if null_fd >= 0 do posix.dup2(null_fd, 0)
	if out_fd >= 0 {
		posix.dup2(out_fd, 1)
		posix.dup2(out_fd, 2)
	}
	if null_fd > 2 do posix.close(null_fd)
	if log_fd > 2 do posix.close(log_fd)
	// Unblock what the GUI blocks for its sigwait thread: the new tier owns its signals.
	empty: posix.sigset_t
	posix.sigemptyset(&empty)
	posix.pthread_sigmask(.SETMASK, &empty, nil)
	posix.execv(exe, argv)
	posix._exit(127)
}
