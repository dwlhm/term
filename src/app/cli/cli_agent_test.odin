package cli

import "core:os"
import "core:testing"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
@(test)
test_cli_unescape :: proc(t: ^testing.T) {
	s1, _, ok1 := app_cli_unescape_raw(`ls -l\r\e[A\x41\\`)
	testing.expect(t, ok1)
	testing.expect_value(t, s1, "ls -l\r\x1b[AA\\")

	_, _, ok2 := app_cli_unescape_raw(`bad\q`)
	testing.expect(t, !ok2)

	_, _, ok3 := app_cli_unescape_raw(`\x4`)
	testing.expect(t, !ok3)

	_, _, ok4 := app_cli_unescape_raw("trailing\\")
	testing.expect(t, !ok4)
}

@(test)
test_cli_parse_new_clean_env :: proc(t: ^testing.T) {
	// A flag without a value, anywhere before --, and not taken as the program.
	spec: proto.Spawn_Msg
	testing.expect(t, app_cli_parse_new({"--clean-env", "-e", "A=1", "--", "env"}, &spec))
	testing.expect_value(t, spec.envc, 2)
	testing.expect_value(t, spec.env[0], rt.SESSION_ENV_CLEAN)
	testing.expect_value(t, spec.argv[0], "env")
	testing.expect(t, app_cli_parse_new({"-d", "/tmp", "--clean-env"}, &spec), "last flag, then the default shell")
	testing.expect_value(t, spec.env[0], rt.SESSION_ENV_CLEAN)
	testing.expect_value(t, spec.argv[1], "-l")
}

@(test)
test_cli_parse_new :: proc(t: ^testing.T) {
	spec: proto.Spawn_Msg
	testing.expect(t, app_cli_parse_new({"-d", "/tmp", "-s", "200x50", "-e", "A=1", "-e", "B=", "--", "make", "test"}, &spec))
	testing.expect_value(t, spec.cwd, "/tmp")
	testing.expect_value(t, spec.size, proto.Size_Msg{cols = 200, rows = 50})
	testing.expect_value(t, spec.envc, 2)
	testing.expect_value(t, spec.env[1], "B=")
	testing.expect_value(t, spec.argc, 2)
	testing.expect_value(t, spec.argv[0], "make")

	testing.expect(t, app_cli_parse_new({}, &spec), "no args = shell")
	testing.expect_value(t, spec.argc, 2)
	testing.expect_value(t, spec.argv[1], "-l") // a login shell, said explicitly
	testing.expect_value(t, spec.size, proto.Size_Msg{cols = 120, rows = 36})

	bad := [][]string{{"-s"}, {"-s", "200"}, {"-s", "0x5"}, {"-s", "x5"}, {"-s", "10000x5"}, {"-s", "5x-1"}, {"-e", "=v"}, {"-e", "NOEQ"}, {"-x", "1"}, {"-d"}}
	for args in bad do testing.expectf(t, !app_cli_parse_new(args, &spec), "rejects %v", args)
	many := make([]string, proto.STREAM_MAX_ARGV + 2, context.temp_allocator)
	many[0] = "--"
	for i in 1..<len(many) do many[i] = "a"
	testing.expect(t, !app_cli_parse_new(many, &spec), "too many args is an error, not a silent cut")
}

@(test)
test_cli_parse_new_notify :: proc(t: ^testing.T) {
	spec: proto.Spawn_Msg
	o: New_Only
	testing.expect(t, app_cli_parse_new({"--notify", "42", "--", "/bin/true"}, &spec, &o))
	testing.expect_value(t, o.notify, "42")
	testing.expect_value(t, spec.argv[0], "/bin/true")
	testing.expect(t, app_cli_parse_new({"--notify", "lead"}, &spec, &o), "a name is resolved later")
	testing.expect_value(t, o.notify, "lead")

	old := os.get_env("TERM_SESSION_ID", context.temp_allocator)
	defer os.set_env("TERM_SESSION_ID", old)
	os.set_env("TERM_SESSION_ID", "7")
	testing.expect(t, app_cli_parse_new({"--notify", "self"}, &spec, &o))
	testing.expect_value(t, o.notify, "7")

	testing.expect(t, !app_cli_parse_new({"--notify", ""}, &spec, &o), "rejects an empty ref")
	os.set_env("TERM_SESSION_ID", "")
	testing.expect(t, !app_cli_parse_new({"--notify", "self"}, &spec, &o), "self needs TERM_SESSION_ID")
	o.notify = "9"
	testing.expect(t, app_cli_parse_new({}, &spec, &o), "no --notify is unchanged")
	testing.expect_value(t, o.notify, "9")
}

@(test)
test_cli_parse_signal :: proc(t: ^testing.T) {
	cases := []struct{s: string, sig: i32}{{"INT", 2}, {"sigterm", 15}, {"SIGKILL", 9}, {"hup", 1}, {"9", 9}, {"64", 64}}
	for c in cases {
		sig, ok := app_cli_parse_signal(c.s)
		testing.expectf(t, ok && sig == c.sig, "%s → %d (got %d %v)", c.s, c.sig, sig, ok)
	}
	for bad in ([]string{"", "0", "65", "SIG", "NOPE", "-2", "SIGSIGINT"}) {
		_, ok := app_cli_parse_signal(bad)
		testing.expectf(t, !ok, "rejects %q", bad)
	}
}
