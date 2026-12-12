package cli

// W4-3c: named grants are owner contract files. Auth and both config dirs
// are replaced with scratch values so no real grant or core is touched.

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
	base, xdg, session: string,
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
	return app_cli_termd([]string{"grant", "ls", "--json"})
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
test_grant_allow_writes_contract_after_auth :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	code := app_cli_grant_allow_with_auth({"client-a", "--class", "observe:sessions=any"}, _grant_fake_auth, &cap)
	testing.expect_value(t, code, 0)
	testing.expect_value(t, cap.calls, 1)
	testing.expect_value(t, cap.reason, "termd grant allow client-a")
	path := _grant_test_path("client-a")
	if !testing.expect(t, os.exists(path), "grant file exists") do return
	data, err := os.read_entire_file(path, context.temp_allocator)
	if testing.expect(t, err == nil, "read grant file") {
		src := string(data)
		testing.expect(t, strings.contains(src, `sessions = "any"`), "contract has observe sessions")
		testing.expect(t, strings.contains(src, `expiry = "24h"`), "contract has the 24h default")
		testing.expect(t, strings.contains(src, "expires_at = "), "contract has an absolute deadline")
	}
	_grant_expect_mode(t, grant_dir(), 0o700)
	_grant_expect_mode(t, path, 0o600)
}

@(test)
test_grant_allow_auth_failure_never_writes :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{problem = .Failed}
	code := app_cli_grant_allow_with_auth({"client-a"}, _grant_fake_auth, &cap)
	testing.expect_value(t, code, 5)
	testing.expect_value(t, cap.calls, 1)
	testing.expect(t, !os.exists(_grant_test_path("client-a")), "no file after Auth_Failed")
}

@(test)
test_grant_allow_rejects_bad_spec_before_auth :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	ctx := Grant_Allow_Capture{{"client-b", "--class", "bogus:sessions=any"}, &cap}
	code, stderr := _grant_capture(posix.FD(2), _grant_allow_capture, &ctx)
	testing.expect_value(t, code, 2)
	testing.expect(t, strings.contains(stderr, "termctl check"), "bad class points to termctl check")
	ctx.args = {"client-b", "--class", "observe:sessions="}
	testing.expect_value(t, app_cli_grant_allow_with_auth(ctx.args, _grant_fake_auth, &cap), 2)
	testing.expect_value(t, app_cli_grant_allow_with_auth({"..\\bad"}, _grant_fake_auth, &cap), 2)
	testing.expect_value(t, app_cli_grant_allow_with_auth({"local"}, _grant_fake_auth, &cap), 2)
	testing.expect_value(t, cap.calls, 0)
	testing.expect(t, !os.exists(_grant_test_path("client-b")), "no file after a bad spec")
}

@(test)
test_grant_allow_deadline_expires :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	code := app_cli_grant_allow_with_auth({"short", "--for", "1s"}, _grant_fake_auth, &cap)
	testing.expect_value(t, code, 0)
	time.sleep(2 * time.Second)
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
	base := []string{"repeat", "--class", "observe:sessions=any"}
	testing.expect_value(t, app_cli_grant_allow_with_auth(base, _grant_fake_auth, &cap), 0)
	next := []string{"repeat", "--class", "act:sessions=own"}
	testing.expect_value(t, app_cli_grant_allow_with_auth(next, _grant_fake_auth, &cap), 1)
	testing.expect_value(t, cap.calls, 1)
	replace := []string{"repeat", "--class", "act:sessions=own", "--replace"}
	testing.expect_value(t, app_cli_grant_allow_with_auth(replace, _grant_fake_auth, &cap), 0)
	testing.expect_value(t, cap.calls, 2)
	data, err := os.read_entire_file(_grant_test_path("repeat"), context.temp_allocator)
	if testing.expect(t, err == nil, "read replaced grant") {
		testing.expect(t, strings.contains(string(data), `act = {sessions = "own"`), "replaced class")
	}
}

@(test)
test_grant_always_has_no_deadline :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	code := app_cli_grant_allow_with_auth({"persistent", "--always"}, _grant_fake_auth, &cap)
	testing.expect_value(t, code, 0)
	data, err := os.read_entire_file(_grant_test_path("persistent"), context.temp_allocator)
	if testing.expect(t, err == nil, "read always grant") {
		src := string(data)
		testing.expect(t, !strings.contains(src, "expires_at = "), "no absolute deadline")
		testing.expect(t, strings.contains(src, `expiry = "never"`), "never expiry")
	}
	res, expired := grant_load(_grant_test_path("persistent"))
	testing.expect(t, res.ok, "always grant is valid")
	testing.expect(t, !expired, "always grant does not expire")
}

@(test)
test_grant_ls_json_includes_named_grant :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	testing.expect_value(t, app_cli_grant_allow_with_auth({"listed"}, _grant_fake_auth, &cap), 0)
	code, out := _grant_capture(posix.FD(1), _grant_ls_capture, nil)
	testing.expect_value(t, code, 2) // no core in the sandbox, grants still print
	testing.expect(t, strings.contains(out, `"grants"`), "JSON has grants")
	testing.expect(t, strings.contains(out, `"name"`), "JSON has a name field")
	testing.expect(t, strings.contains(out, "listed"), "JSON includes the named grant")
}

@(test)
test_grant_check_reports_each_file :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	testing.expect_value(t, app_cli_grant_allow_with_auth({"good"}, _grant_fake_auth, &cap), 0)
	bad := _grant_test_path("broken")
	src := `return term.contract { allow = { observe = {} } }`
	_ = os.write_entire_file(bad, transmute([]u8)src)
	ctx := Grant_Check_Capture{[]string{bad}}
	code, out := _grant_capture(posix.FD(1), _grant_check_capture, &ctx)
	testing.expect_value(t, code, 1)
	testing.expect(t, strings.contains(out, "good.lua"), "good file is reported")
	_, errs := _grant_capture(posix.FD(2), _grant_check_capture, &ctx)
	testing.expect(t, strings.contains(errs, "broken.lua"), "bad file is reported per file")
}

@(test)
test_grant_remove_without_auth :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	cap := Grant_Test_Auth{}
	testing.expect_value(t, app_cli_grant_allow_with_auth({"gone"}, _grant_fake_auth, &cap), 0)
	testing.expect_value(t, app_cli_termd([]string{"grant", "remove", "gone"}), 0)
	testing.expect(t, !os.exists(_grant_test_path("gone")), "file is removed")
	testing.expect_value(t, app_cli_termd([]string{"grant", "remove", "gone"}), 1)
	testing.expect_value(t, app_cli_termd([]string{"grant", "remove", "../bad"}), 2)
	testing.expect_value(t, cap.calls, 1)
}
