package term

// Unit tests for `termctl lease` and `termctl mouse` argument parsers and CLI dispatch.

import "core:os"
import "core:testing"

@(private = "file")
_with_session_env :: proc(val: string) -> (old: string, had: bool) {
	old, had = os.lookup_env("TERM_SESSION_ID", context.allocator)
	if len(val) > 0 do os.set_env("TERM_SESSION_ID", val)
	else do os.unset_env("TERM_SESSION_ID")
	return
}

@(private = "file")
_restore_session_env :: proc(old: string, had: bool) {
	if had do os.set_env("TERM_SESSION_ID", old)
	else do os.unset_env("TERM_SESSION_ID")
	delete(old)
}

@(test)
test_lease_parse_explicit_and_flags :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_lease({"7", "--pass", "--json"})
	testing.expect(t, ok)
	testing.expect_value(t, opts.id, u32(7))
	testing.expect_value(t, opts.pass, true)
	testing.expect_value(t, opts.as_json, true)

	opts2, ok2 := app_cli_parse_lease({"--output=json", "12"})
	testing.expect(t, ok2)
	testing.expect_value(t, opts2.id, u32(12))
	testing.expect_value(t, opts2.pass, false)
	testing.expect_value(t, opts2.as_json, true)

	named, nok := app_cli_parse_lease({"inbox", "--json"})
	testing.expect(t, nok)
	testing.expect_value(t, named.ref, "inbox")
}

@(test)
test_lease_parse_default_target_and_errors :: proc(t: ^testing.T) {
	old, had := _with_session_env("42")
	defer _restore_session_env(old, had)

	opts, ok := app_cli_parse_lease({"--pass"})
	testing.expect(t, ok)
	testing.expect_value(t, opts.id, u32(42))
	testing.expect_value(t, opts.pass, true)

	os.unset_env("TERM_SESSION_ID")
	_, no_id_ok := app_cli_parse_lease({})
	testing.expect(t, !no_id_ok)

	bad := [][]string{
		{"1", "2"},
		{"1", "--release"},
		{"1", "--bogus"},
		{"1", "--output", "yaml"},
	}
	for args in bad {
		_, b_ok := app_cli_parse_lease(args)
		testing.expectf(t, !b_ok, "expected lease parse error for %v", args)
	}
}

@(test)
test_mouse_parse_click_and_scroll :: proc(t: ^testing.T) {
	c1, ok1 := app_cli_parse_mouse({"5", "click", "3", "2", "--button", "right", "--json"})
	testing.expect(t, ok1)
	testing.expect_value(t, c1.id, u32(5))
	testing.expect_value(t, c1.scroll, false)
	testing.expect_value(t, c1.col, u16(3))
	testing.expect_value(t, c1.row, u16(2))
	testing.expect_value(t, c1.button, u8(2))
	testing.expect_value(t, c1.as_json, true)

	s1, ok2 := app_cli_parse_mouse({"5", "scroll", "10", "4", "--up"})
	testing.expect(t, ok2)
	testing.expect_value(t, s1.scroll, true)
	testing.expect_value(t, s1.col, u16(10))
	testing.expect_value(t, s1.row, u16(4))
	testing.expect_value(t, s1.up, true)

	s2, ok3 := app_cli_parse_mouse({"5", "scroll", "1", "1"})
	testing.expect(t, ok3)
	testing.expect_value(t, s2.up, false)

	named, nok := app_cli_parse_mouse({"inbox", "click", "3", "2"})
	testing.expect(t, nok)
	testing.expect_value(t, named.ref, "inbox")
}

@(test)
test_mouse_parse_default_target_and_errors :: proc(t: ^testing.T) {
	old, had := _with_session_env("9")
	defer _restore_session_env(old, had)

	opts, ok := app_cli_parse_mouse({"click", "4", "5", "--button=middle"})
	testing.expect(t, ok)
	testing.expect_value(t, opts.id, u32(9))
	testing.expect_value(t, opts.button, u8(1))
	testing.expect_value(t, opts.col, u16(4))
	testing.expect_value(t, opts.row, u16(5))

	os.unset_env("TERM_SESSION_ID")
	_, no_id := app_cli_parse_mouse({"click", "1", "1"})
	testing.expect(t, !no_id)

	bad := [][]string{
		{},
		{"5", "click", "3"},
		{"5", "drag", "1", "2"},
		{"5", "click", "0", "2"},
		{"5", "click", "3", "0"},
		{"5", "click", "3", "2", "--up"},
		{"5", "click", "3", "2", "--button", "extra"},
		{"5", "scroll", "3", "2", "--button", "left"},
		{"5", "scroll", "3", "2", "--up", "--down"},
		{"5", "click", "3", "2", "--bogus"},
	}
	for args in bad {
		_, b_ok := app_cli_parse_mouse(args)
		testing.expectf(t, !b_ok, "expected mouse parse error for %v", args)
	}
}

@(test)
test_dispatch_lease_and_mouse_help :: proc(t: ^testing.T) {
	cases := [][]string{
		{"termctl", "lease", "--help"},
		{"termctl", "mouse", "--help"},
		{"termctl", "help", "lease"},
		{"termctl", "help", "mouse"},
	}
	for argv in cases {
		handled, code := app_run_control_cli(argv)
		testing.expectf(t, handled && code == 0, "%v: want handled=true code=0, got %v %d", argv, handled, code)
	}
}
