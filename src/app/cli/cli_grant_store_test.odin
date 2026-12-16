package cli

// Named grants (`termctl grant allow <file.lua> [--replace]`, `check`, `ls`):
// auth and config dirs are isolated in scratch dirs so no real grant or core
// is touched. Covers edge cases and security cases (auth failure, symlink,
// loose permissions, exact expiry, corrupt Lua, pure sandbox).

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import auth "../../platform/osauth"

Grant_Test_Auth :: struct {
	calls:   int,
	reason:  string,
	problem: auth.Auth_Error,
}

Grant_Test_Env :: struct {
	base, xdg, session:   string,
	had_xdg, had_session: bool,
}

Grant_Allow_Capture :: struct {
	args: []string,
	auth: ^Grant_Test_Auth,
}

Grant_Check_Capture :: struct { args: []string }
Grant_Capture_Fn :: proc(data: rawptr) -> int

@(private)
_grant_fake_auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (auth.Auth_Method, auth.Auth_Error) {
	_ = tty
	cap := cast(^Grant_Test_Auth)data
	cap.calls += 1
	cap.reason = reason
	return .Touch_Id, cap.problem
}

@(private)
_grant_env_push :: proc() -> Grant_Test_Env {
	tmp := os.get_env("TMPDIR", context.temp_allocator)
	if len(tmp) == 0 do tmp = "/tmp"
	base := fmt.tprintf("%s/term-grant-%d-%d", strings.trim_right(tmp, "/"), os.get_pid(), time.to_unix_nanoseconds(time.now()))
	_ = os.make_directory(base, {.Read_User, .Write_User, .Execute_User})
	e := Grant_Test_Env{base = base}
	e.xdg = os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
	e.session = os.get_env("TERM_SESSION_DIR", context.temp_allocator)
	e.had_xdg = len(e.xdg) > 0
	e.had_session = len(e.session) > 0
	os.set_env("XDG_CONFIG_HOME", base)
	os.set_env("TERM_SESSION_DIR", base)
	return e
}

@(private)
_grant_env_pop :: proc(e: Grant_Test_Env) {
	if e.had_xdg do os.set_env("XDG_CONFIG_HOME", e.xdg); else do os.unset_env("XDG_CONFIG_HOME")
	if e.had_session do os.set_env("TERM_SESSION_DIR", e.session); else do os.unset_env("TERM_SESSION_DIR")
	_ = os.remove_all(e.base)
}

@(private)
_grant_write_input :: proc(e: Grant_Test_Env, filename, content: string) -> string {
	path := fmt.tprintf("%s/%s", e.base, filename)
	_ = os.write_entire_file(path, transmute([]u8)content)
	return path
}

// Capture one fd while a CLI call runs; the pipe's write end closes first so
// read returns instead of blocking.
@(private)
_grant_capture :: proc(fd: posix.FD, fn: Grant_Capture_Fn, data: rawptr) -> (code: int, output: string) {
	p: [2]posix.FD
	if posix.pipe(&p) != .OK do return -1, ""
	defer posix.close(p[0])
	saved := posix.dup(fd)
	defer posix.close(saved)
	posix.dup2(p[1], fd)
	posix.close(p[1])
	code = fn(data)
	posix.dup2(saved, fd)
	buf: [4096]u8
	if n := posix.read(p[0], raw_data(buf[:]), uint(len(buf))); n > 0 do output = strings.clone(string(buf[:n]), context.temp_allocator)
	return
}

_grant_allow_capture :: proc(data: rawptr) -> int {
	ctx := cast(^Grant_Allow_Capture)data
	return app_cli_grant_allow_with_auth(ctx.args, _grant_fake_auth, ctx.auth)
}

_grant_check_capture :: proc(data: rawptr) -> int {
	ctx := cast(^Grant_Check_Capture)data
	return app_cli_grant_check(ctx.args)
}

@(private)
_grant_ls_capture :: proc(data: rawptr) -> int {
	_ = data
	return app_cli_termctl([]string{"grant", "ls", "--json"})
}

@(private)
_grant_test_path :: proc(name: string) -> string {
	path, ok := grant_path(name)
	if !ok do return ""
	return path
}

_grant_expect_mode :: proc(t: ^testing.T, path: string, want: int) {
	st: posix.stat_t
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	if testing.expect(t, posix.stat(cpath, &st) == .OK, fmt.tprintf("stat %s", path)) {
		mode := int(transmute(intrinsics.type_bit_set_underlying_type(posix.mode_t))st.st_mode) // u16 on Darwin, u32 on Linux
		testing.expect(t, mode & 0o777 == want, fmt.tprintf("%s mode", path))
	}
}

@(test)
test_grant_allow_writes_canonical_contract_after_auth :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	in_file := _grant_write_input(e, "worker.lua", `return term.define {
  name = "client-a",
  description = "test worker",
  allow = {
    observe = { sessions = "any", expiry = "8h" },
    act = { sessions = { own = true, 3, "build" }, expiry = "2h" },
  },
  main = function()
    error("main must never be executed by grant allow")
  end,
}`)
	cap := Grant_Test_Auth{}
	code := app_cli_grant_allow_with_auth({in_file}, _grant_fake_auth, &cap)
	testing.expect_value(t, code, 0)
	testing.expect_value(t, cap.calls, 1)
	testing.expect_value(t, cap.reason, "termctl grant allow client-a")
	path := _grant_test_path("client-a")
	if !testing.expect(t, os.exists(path), "grant file exists") do return
	data, err := os.read_entire_file(path, context.temp_allocator)
	if testing.expect(t, err == nil, "read grant file") {
		src := string(data)
		testing.expect(t, strings.contains(src, `name = "client-a"`), "canonical name")
		testing.expect(t, strings.contains(src, `sessions = "any"`), "observe sessions")
		testing.expect(t, strings.contains(src, `expiry = "8h"`), "observe expiry")
		testing.expect(t, strings.contains(src, "expires_at = "), "absolute deadline")
		testing.expect(t, !strings.contains(src, "main"), "main stripped from stored grant")
	}
	_grant_expect_mode(t, grant_dir(), 0o700)
	_grant_expect_mode(t, path, 0o600)
	res, expired := grant_load(path)
	testing.expect(t, res.ok && !expired, "stored grant loads cleanly")
}

@(test)
test_grant_allow_auth_failure_never_writes :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	in_file := _grant_write_input(e, "client-a.lua", `return term.define {
  allow = { observe = { sessions = "any", expiry = "1h" } },
}`)
	cap := Grant_Test_Auth{problem = .Failed}
	code := app_cli_grant_allow_with_auth({in_file}, _grant_fake_auth, &cap)
	testing.expect_value(t, code, 5)
	testing.expect_value(t, cap.calls, 1)
	testing.expect(t, !os.exists(_grant_test_path("client-a")), "no file after Auth_Failed")
}

@(test)
test_grant_allow_rejects_bad_files_before_auth :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}

	corrupt := _grant_write_input(e, "corrupt.lua", "return term.define { allow = ")
	no_allow := _grant_write_input(e, "no_allow.lua", `return term.define { name = "worker" }`)
	empty_allow := _grant_write_input(e, "empty_allow.lua", `return term.define { allow = {} }`)
	local_name := _grant_write_input(e, "local.lua", `return term.define { allow = { observe = { sessions = "any", expiry = "1h" } } }`)
	expired_in := _grant_write_input(e, "old.lua", `return term.define { expires_at = 1, allow = { observe = { sessions = "any", expiry = "1h" } } }`)

	testing.expect_value(t, app_cli_grant_allow_with_auth({corrupt}, _grant_fake_auth, &cap), 2)
	testing.expect_value(t, app_cli_grant_allow_with_auth({no_allow}, _grant_fake_auth, &cap), 2)
	testing.expect_value(t, app_cli_grant_allow_with_auth({empty_allow}, _grant_fake_auth, &cap), 2)
	testing.expect_value(t, app_cli_grant_allow_with_auth({local_name}, _grant_fake_auth, &cap), 2)
	testing.expect_value(t, app_cli_grant_allow_with_auth({expired_in}, _grant_fake_auth, &cap), 2)
	testing.expect_value(t, app_cli_grant_allow_with_auth({"nonexistent.lua"}, _grant_fake_auth, &cap), 2)
	testing.expect_value(t, cap.calls, 0)
}

@(test)
test_grant_allow_deadline_expires_and_exact_boundary :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	in_file := _grant_write_input(e, "short.lua", `return term.define {
  allow = { observe = { sessions = "any", expiry = "1s" } },
}`)
	testing.expect_value(t, app_cli_grant_allow_with_auth({in_file}, _grant_fake_auth, &cap), 0)
	time.sleep(1100 * time.Millisecond)
	res, expired := grant_load(_grant_test_path("short"))
	testing.expect(t, !res.ok, "expired grant is rejected")
	testing.expect(t, expired, "expired flag is set")
	testing.expect(t, strings.contains(res.err, "contract expired"), "expiry reason")
	testing.expect_value(t, app_cli_grant_check(nil), 1)
}

@(test)
test_grant_allow_exists_and_replace :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	f1 := _grant_write_input(e, "repeat.lua", `return term.define {
  allow = { observe = { sessions = "any", expiry = "1h" } },
}`)
	f2 := _grant_write_input(e, "repeat2.lua", `return term.define {
  name = "repeat",
  allow = { act = { sessions = "own", expiry = "2h" } },
}`)
	testing.expect_value(t, app_cli_grant_allow_with_auth({f1}, _grant_fake_auth, &cap), 0)
	testing.expect_value(t, app_cli_grant_allow_with_auth({f2}, _grant_fake_auth, &cap), 1)
	testing.expect_value(t, cap.calls, 1)
	testing.expect_value(t, app_cli_grant_allow_with_auth({f2, "--replace"}, _grant_fake_auth, &cap), 0)
	testing.expect_value(t, cap.calls, 2)
	data, err := os.read_entire_file(_grant_test_path("repeat"), context.temp_allocator)
	if testing.expect(t, err == nil, "read replaced grant") {
		testing.expect(t, strings.contains(string(data), `act = { sessions = "own"`), "replaced class")
	}
}

@(test)
test_grant_never_expiry_has_no_deadline :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	in_file := _grant_write_input(e, "persistent.lua", `return term.define {
  allow = { observe = { sessions = "any", expiry = "never" } },
}`)
	testing.expect_value(t, app_cli_grant_allow_with_auth({in_file}, _grant_fake_auth, &cap), 0)
	data, err := os.read_entire_file(_grant_test_path("persistent"), context.temp_allocator)
	if testing.expect(t, err == nil, "read always grant") {
		src := string(data)
		testing.expect(t, !strings.contains(src, "expires_at = "), "no absolute deadline")
		testing.expect(t, strings.contains(src, `expiry = "never"`), "never expiry")
	}
	res, expired := grant_load(_grant_test_path("persistent"))
	testing.expect(t, res.ok && !expired, "always grant is valid")
}

@(test)
test_grant_security_rejects_symlink_and_loose_permissions :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	in_file := _grant_write_input(e, "sec.lua", `return term.define {
  allow = { observe = { sessions = "any", expiry = "1h" } },
}`)
	testing.expect_value(t, app_cli_grant_allow_with_auth({in_file}, _grant_fake_auth, &cap), 0)
	stored := _grant_test_path("sec")

	// 1. Loose file permission (0644) must be rejected by grant_load and grant check
	testing.expect_value(t, posix.chmod(strings.clone_to_cstring(stored, context.temp_allocator), {.IRUSR, .IWUSR, .IRGRP, .IROTH}), posix.result.OK)
	res_perm, _ := grant_load(stored)
	testing.expect(t, !res_perm.ok, "0644 grant file rejected")
	testing.expect(t, strings.contains(res_perm.err, "permissions are too open"), "permission error text")
	testing.expect_value(t, app_cli_grant_check(nil), 1)
	testing.expect_value(t, posix.chmod(strings.clone_to_cstring(stored, context.temp_allocator), {.IRUSR, .IWUSR}), posix.result.OK)

	// 2. Symlink in grants/ must be rejected by grant_load and grant_write
	sym_path := _grant_test_path("symlinked")
	testing.expect_value(t, posix.symlink(strings.clone_to_cstring(in_file, context.temp_allocator), strings.clone_to_cstring(sym_path, context.temp_allocator)), posix.result.OK)
	res_sym, _ := grant_load(sym_path)
	testing.expect(t, !res_sym.ok, "symlink grant file rejected")
	testing.expect(t, strings.contains(res_sym.err, "symlink"), "symlink error text")
	testing.expect(t, !grant_write(sym_path, "return term.define {}"), "grant_write refuses symlink target")
	_ = os.remove(sym_path)

	// 3. Loose grant directory permission (0755) must be rejected
	gdir := grant_dir()
	testing.expect_value(t, posix.chmod(strings.clone_to_cstring(gdir, context.temp_allocator), {.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IXGRP, .IROTH, .IXOTH}), posix.result.OK)
	res_dir, _ := grant_load(stored)
	testing.expect(t, !res_dir.ok, "0755 grant dir rejected")
	testing.expect(t, !grant_write(stored, "return term.define {}"), "grant_write refuses 0755 dir")
	testing.expect_value(t, posix.chmod(strings.clone_to_cstring(gdir, context.temp_allocator), posix.S_IRWXU), posix.result.OK)
}

@(test)
test_grant_ls_json_includes_named_grant :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	in_file := _grant_write_input(e, "listed.lua", `return term.define {
  allow = { observe = { sessions = "any", expiry = "1h" } },
}`)
	testing.expect_value(t, app_cli_grant_allow_with_auth({in_file}, _grant_fake_auth, &cap), 0)
	code, out := _grant_capture(posix.FD(1), _grant_ls_capture, nil)
	testing.expect_value(t, code, 0) // consistent with `termctl ls --grant`: exit 0 with clients:[]
	testing.expect(t, strings.contains(out, `"grants"`), "JSON has grants")
	testing.expect(t, strings.contains(out, `"name"`), "JSON has a name field")
	testing.expect(t, strings.contains(out, "listed"), "JSON includes the named grant")
}

@(test)
test_grant_check_reports_each_file :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	good_in := _grant_write_input(e, "good.lua", `return term.define {
  allow = { observe = { sessions = "any", expiry = "1h" } },
}`)
	testing.expect_value(t, app_cli_grant_allow_with_auth({good_in}, _grant_fake_auth, &cap), 0)
	bad := _grant_write_input(e, "broken.lua", `return term.define { allow = { observe = {} } }`)
	ctx := Grant_Check_Capture{[]string{bad}}
	code, out := _grant_capture(posix.FD(1), _grant_check_capture, &ctx)
	testing.expect_value(t, code, 1)
	testing.expect(t, strings.contains(out, "good.lua"), "good file is reported")
	_, errs := _grant_capture(posix.FD(2), _grant_check_capture, &ctx)
	testing.expect(t, strings.contains(errs, "broken.lua"), "bad file is reported per file")
}

// 1797492696 is 2026-12-17 07:31:36 UTC. TZ is POSIX syntax: "<+08>-8" is UTC+8.
@(test)
test_grant_expiry_text_is_local_time_with_offset :: proc(t: ^testing.T) {
	old := os.get_env("TZ", context.temp_allocator)
	had := len(old) > 0
	defer {
		if had do os.set_env("TZ", old); else do os.unset_env("TZ")
		posix.tzset()
	}
	deadline := i64(1797492696) * 1_000_000_000
	os.set_env("TZ", "UTC0")
	posix.tzset()
	testing.expect_value(t, _grant_expiry_text(deadline), "until 2026-12-17 07:31 +0000")
	os.set_env("TZ", "<+08>-8")
	posix.tzset()
	testing.expect_value(t, _grant_expiry_text(deadline), "until 2026-12-17 15:31 +0800")
	testing.expect_value(t, _grant_expiry_text(0), "always")
}

@(test)
test_grant_ls_json_carries_expires_at_seconds :: proc(t: ^testing.T) {
	grants := []Grant_Entry{
		{name = "prod", path = "/g/prod.lua", expiry = "until x", expires_at = i64(1797492696) * 1_000_000_000},
		{name = "dev", path = "/g/dev.lua", expiry = "always"},
	}
	text := _grant_ls_json_text(nil, grants)
	testing.expectf(t, strings.contains(text, `"expires_at": 1797492696`), "seconds in JSON: %s", text)
	testing.expectf(t, strings.contains(text, `"expires_at": 0`), "0 for no deadline: %s", text)
}
