package term

// Ids, counts and deadlines on the command line and in grant files are
// decimal numbers. core:strconv wraps one that overflows round with ok = true,
// so 18446744073709551623 (2^64 + 7) named session 7: a grant or a pairing
// for the wrong session, or SIGHUP for a signal number of 2^64 + 1.

import "core:fmt"
import "core:os"
import "core:testing"

@(private = "file")
_LIVE := [1]u32{7}

@(private = "file")
_live_7 :: proc(data: rawptr) -> (ids: []u32, code: int) {
	return _LIVE[:], 0
}

@(test)
test_grant_session_ids_parse_decimal_only :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	auth := Grant_Test_Auth{}
	if !testing.expect_value(t, app_cli_grant_allow_with_io({"g", "--class", "observe:sessions=own"}, _grant_fake_auth, &auth, _live_7, nil), 0) do return
	path, _ := grant_path("g")
	before, _ := os.read_entire_file(path, context.temp_allocator)
	for id in ([]string{"18446744073709551623", "4294967303", "+7", "0x7", "7_0"}) {
		code := app_cli_grant_allow_with_io({"g", "--session", id}, _grant_fake_auth, &auth, _live_7, nil)
		testing.expectf(t, code == 2, "grant allow g --session %s is refused, got %d", id, code)
		after, _ := os.read_entire_file(path, context.temp_allocator)
		testing.expectf(t, string(after) == string(before), "grant allow g --session %s links nothing", id)
	}
	testing.expect_value(t, app_cli_grant_allow_with_io({"g", "--session", "7"}, _grant_fake_auth, &auth, _live_7, nil), 0)
	auth.calls = 0

	_pair_grant(t, "laptop-b", &auth)
	for id in ([]string{"18446744073709551623", "4294967303", "+7"}) {
		p := Pair_Test_Io{code = {'4', '8', '2', '9', '1', '7'}, result = _pair_result(0xA5)}
		code, _, _ := _pair_run({"laptop-b", "--code", "--session", id}, "y\n", &p, &auth)
		testing.expectf(t, code == 2 && p.starts == 0, "grant pair --session %s is refused, got %d", id, code)
	}
}

@(test)
test_grant_deadline_refuses_overflow :: proc(t: ^testing.T) {
	for src in ([]string{"expires_at = 18446744073709551617\n", "expires_at = 9223372036854775808\n"}) {
		_, found, valid := grant_deadline(src)
		testing.expectf(t, found && !valid, "%q is an invalid deadline", src)
	}
	d, found, valid := grant_deadline("expires_at = 9223372036854775807\n")
	testing.expect(t, found && valid && d == max(i64), "the largest i64 deadline parses")
}

@(test)
test_cli_ids_parse_decimal_only :: proc(t: ^testing.T) {
	for s in ([]string{"18446744073709551617", "4294967297", "+1", "0x1", "1_0"}) {
		_, ok := _parse_id(s)
		testing.expectf(t, !ok, "id %q is refused", s)
		_, sig_ok := app_cli_parse_signal(s)
		testing.expectf(t, !sig_ok, "signal %q is refused", s)
		opts, _ := app_parse_cli_args({"term", "--attach-window", s})
		testing.expectf(t, opts.attach_session_id == 0, "--attach-window %s names no session, got %d", s, opts.attach_session_id)
		tg := _parse_target(fmt.tprintf("@e%s", s))
		testing.expectf(t, !(tg.kind == .Ref && tg.ref == 1), "target @e%s is not @e1", s)
	}
	_, _, pos_ok := _parse_pos("4294967297,1")
	testing.expect(t, !pos_ok, "a window position that overflows i32 is refused")
	tg := _parse_target("65537,1")
	testing.expect(t, !(tg.kind == .Pos && tg.row == 1), "row 65537 is not row 1")
	id, ok := _parse_id("7")
	testing.expect(t, ok && id == 7, "a plain id parses")
	sig, sig_ok := app_cli_parse_signal("9")
	testing.expect(t, sig_ok && sig == 9, "a plain signal parses")
}
