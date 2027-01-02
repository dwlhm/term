package feature_session_runtime_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import ipc "../../../../packages/ipc"
import proto "../"

@(private = "file")
dir_counter: int

@(private = "file")
Env_Snapshot :: struct {
	value: string,
	found: bool,
}

@(private = "file")
env_save :: proc(key: string) -> Env_Snapshot {
	value, found := os.lookup_env(key, context.temp_allocator)
	return Env_Snapshot{value = value, found = found}
}

@(private = "file")
env_restore :: proc(key: string, snap: Env_Snapshot) {
	if snap.found {
		os.set_env(key, snap.value)
	} else {
		os.unset_env(key)
	}
}

// perms_0700: a private dir's mode (shared by the session_runtime tests).
perms_0700 :: proc() -> os.Permissions {
	return os.Permissions{.Read_User, .Write_User, .Execute_User}
}

// unique_dir creates a fresh private dir under the real $TMPDIR.
@(private = "file")
unique_dir :: proc(t: ^testing.T) -> string {
	tmp := os.get_env("TMPDIR", context.temp_allocator)
	if len(tmp) == 0 {
		tmp = "/tmp"
	}
	cnt := sync.atomic_add(&dir_counter, 1)
	path := fmt.tprintf("%s/ipct-%d-%d", tmp, int(posix.getpid()), cnt)
	if err := os.make_directory(path, perms_0700()); err != os.ERROR_NONE {
		testing.fail_now(t, "cannot create test dir")
	}
	return path
}

@(private = "file")
group_other :: proc() -> posix.mode_t {
	return posix.mode_t{.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
}

@(private = "file")
owner_rwx :: proc() -> posix.mode_t {
	return posix.mode_t{.IRUSR, .IWUSR, .IXUSR}
}

@(private = "file")
lstat_path :: proc(t: ^testing.T, path: string) -> posix.stat_t {
	st: posix.stat_t
	c := strings.clone_to_cstring(path, context.temp_allocator)
	testing.expect_value(t, posix.lstat(c, &st), posix.result.OK)
	return st
}

@(private = "file")
chmod_path :: proc(t: ^testing.T, path: string, mode: posix.mode_t) {
	c := strings.clone_to_cstring(path, context.temp_allocator)
	testing.expect_value(t, posix.chmod(c, mode), posix.result.OK)
}

@test
test_default_path_creates_private_dir :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)

	base := scratch_env(t)
	defer os.remove_all(base)

	buf: [512]u8
	path, err := proto.ctl_socket_path(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	if err.kind != .None {
		return
	}
	want := fmt.tprintf("%s/%s/ctl.sock", base, proto.APP_NAME)
	testing.expect_value(t, path, want)

	dir := path[:len(path) - len("/ctl.sock")]
	st := lstat_path(t, dir)
	testing.expect(t, posix.S_ISDIR(st.st_mode), "socket dir must be a directory")
	testing.expect(t, card(st.st_mode & group_other()) == 0, "socket dir must be 0700")
	testing.expect(t, card(st.st_mode & owner_rwx()) == card(owner_rwx()), "owner must have rwx")
}

@test
test_default_path_uses_home_local_state_and_creates_parents :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)

	base := scratch_env(t)
	defer os.remove_all(base)
	os.unset_env(proto.XDG_STATE_ENV)
	os.set_env(proto.HOME_ENV, base)

	buf: [512]u8
	dir, err := proto.session_dir(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, dir, fmt.tprintf("%s/.local/state/%s", base, proto.APP_NAME))

	st := lstat_path(t, dir)
	testing.expect(t, posix.S_ISDIR(st.st_mode), "home state dir must be a directory")
	testing.expect(t, card(st.st_mode & group_other()) == 0, "home state dir must be 0700")
}

@test
test_default_path_falls_back_to_tmpdir_when_home_unset_or_too_long :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)

	base := scratch_env(t)
	defer os.remove_all(base)
	os.unset_env(proto.XDG_STATE_ENV)
	os.unset_env(proto.HOME_ENV)

	buf: [512]u8
	dir, err := proto.session_dir(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, dir, fmt.tprintf("%s/%s-%d", base, proto.APP_NAME, int(posix.getuid())))

	// Overly long HOME falls back cleanly to TMPDIR instead of failing to start.
	long_home := fmt.tprintf("/%s", strings.repeat("h", 85, context.temp_allocator))
	os.set_env(proto.HOME_ENV, long_home)
	dir, err = proto.session_dir(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, dir, fmt.tprintf("%s/%s-%d", base, proto.APP_NAME, int(posix.getuid())))
}

@test
test_default_path_rejects_open_dir :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)

	base := scratch_env(t)
	defer os.remove_all(base)

	dir := fmt.tprintf("%s/%s", base, proto.APP_NAME)
	testing.expect(t, os.make_directory(dir, perms_0700()) == os.ERROR_NONE, "precreate dir")
	chmod_path(t, dir, posix.mode_t{.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IXGRP, .IROTH, .IXOTH})

	buf: [512]u8
	path, err := proto.ctl_socket_path(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path)
	testing.expect_value(t, path, "")
}

@test
test_default_path_rejects_symlink :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)

	base := scratch_env(t)
	defer os.remove_all(base)

	target := fmt.tprintf("%s/target-%d", base, int(posix.getuid()))
	testing.expect(t, os.make_directory(target, perms_0700()) == os.ERROR_NONE, "target dir")
	link := fmt.tprintf("%s/%s", base, proto.APP_NAME)
	testing.expect(t, os.symlink(target, link) == os.ERROR_NONE, "symlink")

	buf: [512]u8
	_, err := proto.ctl_socket_path(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path)
}

@test
test_existing_session_dir_succeeds_under_readonly_parent :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)

	base := scratch_env(t)
	defer {
		chmod_path(t, base, owner_rwx())
		os.remove_all(base)
	}
	dir := fmt.tprintf("%s/%s", base, proto.APP_NAME)
	testing.expect(t, os.make_directory(dir, perms_0700()) == os.ERROR_NONE, "precreate dir")
	// Remove write permission on parent: mkdir would fail with EACCES, lstat-first succeeds.
	chmod_path(t, base, posix.mode_t{.IRUSR, .IXUSR})

	buf: [512]u8
	got, err := proto.session_dir(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, got, dir)

	// Missing dir inside a non-writable parent reports Permission_Denied (not Unsafe_Path).
	if posix.geteuid() == 0 do return // root writes there anyway
	os.set_env(proto.SESSION_DIR_ENV, fmt.tprintf("%s/missing", base))
	_, merr := proto.session_dir(buf[:])
	testing.expect_value(t, merr.kind, ipc.Error_Kind.Permission_Denied)
}

@test
test_env_override_and_too_long :: proc(t: ^testing.T) {
	sock_snap := env_save(proto.CTL_SOCK_ENV)
	defer env_restore(proto.CTL_SOCK_ENV, sock_snap)

	buf: [512]u8
	os.set_env(proto.CTL_SOCK_ENV, "/x/y.sock")
	path, err := proto.ctl_socket_path(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, path, "/x/y.sock")

	long: [200]u8
	for i in 0 ..< len(long) {
		long[i] = 'a'
	}
	os.set_env(proto.CTL_SOCK_ENV, string(long[:]))
	path, err = proto.ctl_socket_path(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path) // too long for sun_path
	testing.expect_value(t, path, "")
	os.unset_env(proto.CTL_SOCK_ENV)
}

// scratch_env points TMPDIR and XDG_STATE_HOME at a fresh dir and clears both
// session overrides; the returned base is removed by the caller.
@(private = "file")
scratch_env :: proc(t: ^testing.T) -> string {
	base := unique_dir(t)
	os.set_env("TMPDIR", base)
	os.set_env(proto.XDG_STATE_ENV, base)
	os.unset_env(proto.CTL_SOCK_ENV)
	os.unset_env(proto.SESSION_DIR_ENV)
	return base
}

@(private = "file")
Env_All :: struct { tmp, xdg, home, sock, dir: Env_Snapshot }

@(private = "file")
env_save_all :: proc() -> Env_All {
	return {
		env_save("TMPDIR"),
		env_save(proto.XDG_STATE_ENV),
		env_save(proto.HOME_ENV),
		env_save(proto.CTL_SOCK_ENV),
		env_save(proto.SESSION_DIR_ENV),
	}
}

@(private = "file")
env_restore_all :: proc(s: Env_All) {
	env_restore("TMPDIR", s.tmp)
	env_restore(proto.XDG_STATE_ENV, s.xdg)
	env_restore(proto.HOME_ENV, s.home)
	env_restore(proto.CTL_SOCK_ENV, s.sock)
	env_restore(proto.SESSION_DIR_ENV, s.dir)
}

// The control socket lives in the session dir: a sandbox's TERM_SESSION_DIR
// never reaches the shared GUI (quit-scope EC-3..5).
@test
test_ctl_socket_follows_session_dir :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)
	base := scratch_env(t)
	defer os.remove_all(base)

	buf: [512]u8
	sess := fmt.tprintf("%s/sess", base)
	os.set_env(proto.SESSION_DIR_ENV, sess)
	path, err := proto.ctl_socket_path(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, path, fmt.tprintf("%s/ctl.sock", sess))

	os.set_env(proto.SESSION_DIR_ENV, "")
	path, err = proto.ctl_socket_path(buf[:])
	testing.expect_value(t, path, fmt.tprintf("%s/%s/ctl.sock", base, proto.APP_NAME))

	os.set_env(proto.SESSION_DIR_ENV, sess)
	os.set_env(proto.CTL_SOCK_ENV, "/x/y.sock")
	path, err = proto.ctl_socket_path(buf[:])
	testing.expect_value(t, path, "/x/y.sock")
}

// A dir too long for a socket fails instead of falling back to the shared
// dir (EC-5, incident 2026-11-24).
@test
test_ctl_socket_long_session_dir_fails :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)
	base := scratch_env(t)
	defer os.remove_all(base)

	os.set_env(proto.SESSION_DIR_ENV, fmt.tprintf("%s/%s", base, strings.repeat("d", 90, context.temp_allocator)))
	buf: [512]u8
	path, err := proto.ctl_socket_path(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path)
	testing.expect_value(t, path, "")
}

// An override longer than the env buffer is an error, not "unset" (EC-15).
@test
test_session_dir_long_env_is_rejected :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)
	base := scratch_env(t)
	defer os.remove_all(base)

	buf: [512]u8
	long := strings.repeat("a", 300, context.temp_allocator)
	os.set_env(proto.SESSION_DIR_ENV, fmt.tprintf("/%s", long))
	dir, err := proto.session_dir(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path)
	testing.expect_value(t, dir, "")
	_, err = proto.ctl_socket_path(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path)

	os.unset_env(proto.SESSION_DIR_ENV)
	os.set_env(proto.CTL_SOCK_ENV, fmt.tprintf("/%s", long))
	_, err = proto.ctl_socket_path(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path)
}

// Tier logs stay in the shared state dir whatever the overrides (EC-14).
@test
test_log_path_stays_shared :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)
	base := scratch_env(t)
	defer os.remove_all(base)

	want := fmt.tprintf("%s/%s/core.log", base, proto.APP_NAME)
	buf: [512]u8
	got, err := proto.log_path(buf[:], proto.CORE_LOG)
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, got, want)
	os.set_env(proto.SESSION_DIR_ENV, fmt.tprintf("%s/sess", base))
	os.set_env(proto.CTL_SOCK_ENV, fmt.tprintf("%s/other/ctl.sock", base))
	got, err = proto.log_path(buf[:], proto.CORE_LOG)
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, got, want)
}

// A log is a plain file: a state dir too long for a unix socket still logs.
@test
test_log_path_takes_a_tmpdir_longer_than_a_socket_path :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)
	base := scratch_env(t)
	defer os.remove_all(base)
	tmp := fmt.tprintf("%s/%s", base, strings.repeat("t", 120, context.temp_allocator))
	testing.expect(t, os.make_directory(tmp, {.Read_User, .Write_User, .Execute_User}) == nil, "long state dir made")
	os.set_env(proto.XDG_STATE_ENV, tmp)

	want := fmt.tprintf("%s/%s/audit.jsonl", tmp, proto.APP_NAME)
	testing.expect(t, len(want) >= len(posix.sockaddr_un{}.sun_path), "longer than a socket path")
	buf: [512]u8
	got, err := proto.log_path(buf[:], proto.AUDIT_LOG)
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, got, want)

	// A path the caller's buffer cannot hold is an error, never a stand-in.
	small: [32]u8
	got, err = proto.log_path(small[:], proto.AUDIT_LOG)
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path)
	testing.expect_value(t, got, "")
}

// A session dir must fit the longest socket a tier binds in it, the holder's
// "h.<8 hex>.sock", plus sun_path's NUL. A dir one byte longer is refused up
// front, whether it comes from TERM_SESSION_DIR, XDG_STATE_HOME, or TMPDIR:
// it used to pass, then the core could not bind its holder socket and failed
// to start.
@test
test_session_dir_fits_the_holder_socket :: proc(t: ^testing.T) {
	saved := env_save_all()
	defer env_restore_all(saved)
	base := scratch_env(t)
	defer os.remove_all(base)

	HOLDER_SOCKET_LEN :: len("h.") + 8 + len(".sock")
	max_dir := len(posix.sockaddr_un{}.sun_path) - 1 - HOLDER_SOCKET_LEN - 1
	pad :: proc(base: string, n: int) -> string {
		return fmt.tprintf("%s/%s", base, strings.repeat("d", n - len(base) - 1, context.temp_allocator))
	}
	buf: [256]u8

	os.set_env(proto.SESSION_DIR_ENV, pad(base, max_dir))
	dir, err := proto.session_dir(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, len(dir), max_dir)

	os.set_env(proto.SESSION_DIR_ENV, pad(base, max_dir + 1))
	dir, err = proto.session_dir(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path)
	testing.expect_value(t, dir, "")

	os.unset_env(proto.SESSION_DIR_ENV)
	xdg_tail := fmt.tprintf("/%s", proto.APP_NAME)
	xdg := pad(base, max_dir + 1 - len(xdg_tail))
	testing.expect(t, os.make_directory(xdg, {.Read_User, .Write_User, .Execute_User}) == nil, "XDG_STATE_HOME made")
	os.set_env(proto.XDG_STATE_ENV, xdg)
	dir, err = proto.session_dir(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path)
	testing.expect_value(t, dir, "")

	os.unset_env(proto.XDG_STATE_ENV)
	os.unset_env(proto.HOME_ENV)
	tail := fmt.tprintf("/%s-%d", proto.APP_NAME, int(posix.getuid()))
	tmp := pad(base, max_dir + 1 - len(tail))
	testing.expect(t, os.make_directory(tmp, {.Read_User, .Write_User, .Execute_User}) == nil, "TMPDIR made")
	os.set_env("TMPDIR", tmp)
	dir, err = proto.session_dir(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.Unsafe_Path)
	testing.expect_value(t, dir, "")
}
