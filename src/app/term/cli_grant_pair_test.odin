package term

// W4-5b1: the owner's side of local pairing. OS auth, the core link and the
// TTY answer are all injected; only the grant directory is scratch.

import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import auth "../../platform/osauth"
import proto "../../features/session_proto"

Pair_Test_Io :: struct {
	auth:        ^Grant_Test_Auth,
	code:        [6]u8,
	result:      proto.Pair_Result,
	start_err:   Pair_Error,
	confirm_err: Pair_Error,
	starts:      int,
	confirms:    int,
	confirm_ok:  bool,
	confirm_code: [6]u8,
}

_pair_test_auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (auth.Auth_Method, auth.Auth_Error) {
	_ = tty
	p := cast(^Pair_Test_Io)data
	p.auth.calls += 1
	p.auth.reason = reason
	return .Touch_Id, p.auth.problem
}

_pair_test_start :: proc(data: rawptr, session: u32, name: string) -> ([6]u8, Pair_Error) {
	_ = session
	_ = name
	p := cast(^Pair_Test_Io)data
	p.starts += 1
	if p.start_err != .None do return {}, p.start_err
	return p.code, .None
}

_pair_test_confirm :: proc(data: rawptr, session: u32, ok: bool, code: [6]u8) -> (proto.Pair_Result, Pair_Error) {
	_ = session
	p := cast(^Pair_Test_Io)data
	p.confirms += 1
	p.confirm_ok = ok
	p.confirm_code = code
	if p.confirm_err != .None do return {}, p.confirm_err
	if !ok do return {}, .None
	return p.result, .None
}

_pair_test_ask :: proc(data: rawptr, code: [6]u8, name: string, tty: posix.FD) -> bool {
	_ = data
	_ = code
	_ = name
	buf: [64]u8
	n := pair_read_answer(tty, buf[:])
	return pair_confirm_yes(buf[:n])
}

_pair_test_io :: proc(p: ^Pair_Test_Io) -> Pair_Io {
	return {
		data = p,
		start = _pair_test_start,
		confirm = _pair_test_confirm,
		ask = _pair_test_ask,
	}
}

_pair_answer_pipe :: proc(answer: string) -> posix.FD {
	p: [2]posix.FD
	if posix.pipe(&p) != .OK do return -1
	_ = posix.write(p[1], raw_data(transmute([]u8)answer), uint(len(answer)))
	posix.close(p[1])
	return p[0]
}

_pair_result :: proc(remote: u8) -> proto.Pair_Result {
	res := proto.Pair_Result{session = 7, name = "laptop-b", ok = true}
	for i in 0 ..< 32 do res.local_public[i] = u8(i + 1)
	for i in 0 ..< 32 do res.local_private[i] = u8(i + 64)
	for i in 0 ..< 32 do res.remote_public[i] = remote
	return res
}

// _pair_run captures both streams from one CLI call; a pipe stands in for the
// owner's TTY so y/n is read through the same seam as production.
_pair_run :: proc(args: []string, answer: string, p: ^Pair_Test_Io, auth: ^Grant_Test_Auth) -> (code: int, out, err: string) {
	p.auth = auth
	tty := _pair_answer_pipe(answer)
	if tty < 0 do return -1, "", ""
	defer posix.close(tty)
	out_pipe, err_pipe: [2]posix.FD
	if posix.pipe(&out_pipe) != .OK || posix.pipe(&err_pipe) != .OK do return -1, "", ""
	defer posix.close(out_pipe[0])
	defer posix.close(err_pipe[0])
	saved_out, saved_err := posix.dup(posix.FD(1)), posix.dup(posix.FD(2))
	posix.dup2(out_pipe[1], posix.FD(1))
	posix.dup2(err_pipe[1], posix.FD(2))
	posix.close(out_pipe[1])
	posix.close(err_pipe[1])
	code = app_cli_grant_pair_with(args, _pair_test_auth, _pair_test_io(p), tty)
	posix.dup2(saved_out, posix.FD(1))
	posix.dup2(saved_err, posix.FD(2))
	posix.close(saved_out)
	posix.close(saved_err)
	buf: [4096]u8
	if n := posix.read(out_pipe[0], raw_data(buf[:]), uint(len(buf))); n > 0 do out = strings.clone(string(buf[:n]), context.temp_allocator)
	if n := posix.read(err_pipe[0], raw_data(buf[:]), uint(len(buf))); n > 0 do err = strings.clone(string(buf[:n]), context.temp_allocator)
	return
}

_pair_grant :: proc(t: ^testing.T, name: string, auth: ^Grant_Test_Auth) {
	_ = t
	testing.expect_value(t, app_cli_grant_allow_with_auth({name}, _grant_fake_auth, auth), 0)
	auth.calls = 0
}

@(test)
test_pair_yes_stores_keys_after_auth_and_prompt :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	auth := Grant_Test_Auth{}
	_pair_grant(t, "laptop-b", &auth)
	p := Pair_Test_Io{code = {'4', '8', '2', '9', '1', '7'}, result = _pair_result(0xA5)}
	code, out, err := _pair_run({"laptop-b", "--code", "--session", "7"}, "y\n", &p, &auth)
	testing.expect_value(t, code, 0)
	testing.expect(t, len(err) == 0, "no error on acceptance")
	testing.expect(t, strings.contains(out, "kode: 482 917"), out)
	testing.expect(t, strings.contains(out, "cocokkan dengan layar laptop-b, ketik y untuk menerima"), out)
	testing.expect_value(t, auth.calls, 1)
	testing.expect_value(t, auth.reason, "termd grant pair laptop-b")
	testing.expect_value(t, p.starts, 1)
	testing.expect_value(t, p.confirms, 1)
	testing.expect(t, p.confirm_ok, "CONFIRM true")
	testing.expect(t, p.confirm_code == p.code, "CONFIRM carries the code that was displayed")
	path, ok := pair_path("laptop-b")
	if !testing.expect(t, ok && os.exists(path), "pair file exists") do return
	_grant_expect_mode(t, path, 0o600)
	stored, read_ok := pair_read("laptop-b")
	testing.expect(t, read_ok && stored.local_public == p.result.local_public && stored.local_private == p.result.local_private && stored.remote_public == p.result.remote_public, "pair file holds both keys")
}

@(test)
test_pair_no_refuses_without_any_state :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	auth := Grant_Test_Auth{}
	_pair_grant(t, "laptop-b", &auth)
	p := Pair_Test_Io{code = {'4', '8', '2', '9', '1', '7'}, result = _pair_result(0xA5)}
	code, _, err := _pair_run({"laptop-b", "--code", "--session", "7"}, "n\n", &p, &auth)
	testing.expect_value(t, code, 5)
	testing.expect(t, strings.contains(err, "Key_Mismatch"), err)
	testing.expect_value(t, p.starts, 1)
	testing.expect_value(t, p.confirms, 1)
	testing.expect(t, !p.confirm_ok, "CONFIRM false")
	testing.expect(t, !pair_exists("laptop-b"), "refusal stores nothing")
}

@(test)
test_pair_auth_failure_never_starts :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	auth := Grant_Test_Auth{}
	_pair_grant(t, "laptop-b", &auth)
	auth.problem = .Failed
	p := Pair_Test_Io{result = _pair_result(0xA5)}
	code, _, err := _pair_run({"laptop-b", "--code", "--session", "7"}, "y\n", &p, &auth)
	testing.expect_value(t, code, 5)
	testing.expect(t, strings.contains(err, "Auth_Failed"), err)
	testing.expect_value(t, auth.calls, 1)
	testing.expect_value(t, p.starts, 0)
	testing.expect(t, !pair_exists("laptop-b"), "failed auth stores nothing")
}

@(test)
test_pair_requires_a_named_grant :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	auth := Grant_Test_Auth{}
	p := Pair_Test_Io{result = _pair_result(0xA5)}
	code, _, err := _pair_run({"missing", "--code", "--session", "7"}, "y\n", &p, &auth)
	testing.expect_value(t, code, 1)
	testing.expect(t, strings.contains(err, "no such grant"), err)
	testing.expect_value(t, auth.calls, 1)
	testing.expect_value(t, p.starts, 0)
}

@(test)
test_pair_start_timeout_exits_three :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	auth := Grant_Test_Auth{}
	_pair_grant(t, "laptop-b", &auth)
	p := Pair_Test_Io{start_err = .Timeout, result = _pair_result(0xA5)}
	code, _, err := _pair_run({"laptop-b", "--code", "--session", "7"}, "y\n", &p, &auth)
	testing.expect_value(t, code, 3)
	testing.expect(t, strings.contains(err, "Timeout"), err)
	testing.expect_value(t, p.confirms, 0)
	testing.expect(t, !pair_exists("laptop-b"), "timeout stores nothing")
}

@(test)
test_pair_changed_remote_key_needs_replace :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	auth := Grant_Test_Auth{}
	_pair_grant(t, "laptop-b", &auth)
	first := Pair_Test_Io{result = _pair_result(0xA5)}
	first_code, _, _ := _pair_run({"laptop-b", "--code", "--session", "7", "--replace"}, "y\n", &first, &auth)
	testing.expect_value(t, first_code, 0)
	changed := Pair_Test_Io{result = _pair_result(0x5A)}
	args := []string{"laptop-b", "--code", "--session", "7"}
	code, _, err := _pair_run(args, "y\n", &changed, &auth)
	testing.expect_value(t, code, 5)
	testing.expect(t, strings.contains(err, "kunci remote berubah"), err)
	stored, _ := pair_read("laptop-b")
	testing.expect_value(t, stored.remote_public[0], u8(0xA5))
	args = []string{"laptop-b", "--code", "--session", "7", "--replace"}
	code, _, _ = _pair_run(args, "y\n", &changed, &auth)
	testing.expect_value(t, code, 0)
	stored, _ = pair_read("laptop-b")
	testing.expect_value(t, stored.remote_public[0], u8(0x5A))
}

@(test)
test_pair_unpair_clears_the_marker :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	auth := Grant_Test_Auth{}
	_pair_grant(t, "laptop-b", &auth)
	p := Pair_Test_Io{result = _pair_result(0xA5)}
	code, _, _ := _pair_run({"laptop-b", "--code", "--session", "7"}, "y\n", &p, &auth)
	testing.expect_value(t, code, 0)
	_, ls := _grant_capture(posix.FD(1), _grant_ls_capture, nil)
	testing.expect(t, strings.contains(ls, `"paired": true`), "grant ls JSON carries paired")
	testing.expect_value(t, app_cli_grant_unpair({"laptop-b"}), 0)
	testing.expect(t, !pair_exists("laptop-b"), "unpair removes the .pair file")
	_, ls = _grant_capture(posix.FD(1), _grant_ls_capture, nil)
	testing.expect(t, !strings.contains(ls, `"paired": true`), "marker is gone after unpair")
}
