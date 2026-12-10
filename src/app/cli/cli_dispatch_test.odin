package cli

// Dispatch unit tests of the termctl and termd verb tables (args after the
// binary name). GUI verbs belong to term (docs/SPEC.md §3.2): termctl refuses them.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:testing"
import plat_ipc "../../../packages/ipc"

@(test)
test_dispatch_termctl :: proc(t: ^testing.T) {
	ok_cases := [][]string{
		{"termctl", "--help"},
		{"termctl", "ls", "--help"},
		{"termctl", "help", "new"},
		{"termctl", "run", "--help"},
		{"termctl", "program", "--help"},
		{"termctl", "skill", "--help"},
		{"termctl", "studio", "--help"},
		{"termctl", "tell", "--help"},
		{"termctl", "queue", "--help"},
		{"termctl", "--version"},
	}
	for argv in ok_cases do testing.expectf(t, app_cli_termctl(argv[1:]) == 0, "%v: want 0", argv)

	bad_cases := [][]string{
		{"termctl"},
		{"termctl", "top"},
		{"termctl", "view", "ls"},
		{"termctl", "group", "ls"},
		{"termctl", "tab", "new"},
		{"termctl", "pane", "split"},
		{"termctl", "attach", "1"},
		{"termctl", "show"},
		{"termctl", "split", "right"},
		{"termctl", "quit"},
		{"termctl", "next"},
		{"termctl", "answer"},
		{"termctl", "progress"},
		{"termctl", "result"},
		{"termctl", "bogus"},
		{"termctl", "run"},
		{"termctl", "program"},
		{"termctl", "skill"},
	}
	for argv in bad_cases do testing.expectf(t, app_cli_termctl(argv[1:]) == 2, "%v: want 2", argv)
}

@(test)
test_dispatch_termd :: proc(t: ^testing.T) {
	ok_cases := [][]string{
		{"termd", "--help"},
		{"termd", "status", "--help"},
		{"termd", "stop", "--help"},
		{"termd", "grant", "--help"},
		{"termd", "kick", "--help"},
		{"termd", "--version"},
	}
	for argv in ok_cases do testing.expectf(t, app_cli_termd(argv[1:]) == 0, "%v: want 0", argv)

	bad_cases := [][]string{
		{"termd"},
		{"termd", "stop"},
		{"termd", "stop", "--bogus"},
		{"termd", "grant"},
		{"termd", "grant", "bogus"},
		{"termd", "grant", "ls", "--bogus"},
		{"termd", "kick"},
		{"termd", "kick", "abc"},
		{"termd", "detach", "1"},
		{"termd", "ls"},
		{"termd", "status", "--bogus"},
	}
	for argv in bad_cases do testing.expectf(t, app_cli_termd(argv[1:]) == 2, "%v: want 2", argv)
}

@(test)
test_termd_status_no_server_never_spawns :: proc(t: ^testing.T) {
	old_dir, had_dir := os.lookup_env("TERM_SESSION_DIR", context.allocator)
	defer {
		if had_dir do os.set_env("TERM_SESSION_DIR", old_dir)
		else do os.unset_env("TERM_SESSION_DIR")
		delete(old_dir)
	}
	dir := fmt.aprintf("/tmp/tdst-%d", os.get_pid())
	defer {
		os.remove_all(dir)
		delete(dir)
	}
	os.set_env("TERM_SESSION_DIR", dir)

	testing.expect_value(t, app_cli_termd({"status"}), 2)
	testing.expect_value(t, app_cli_termd({"status", "--json"}), 2)

	sock, _ := filepath.join({dir, "core.sock"}, context.temp_allocator)
	testing.expect(t, !os.exists(sock), "termd status must not auto-spawn core")
}

@(test)
test_termd_status_json_and_errors :: proc(t: ^testing.T) {
	want := Status_Json{
		running      = true,
		version      = "2.1.1",
		link_version = "0.7.0",
		socket       = "/tmp/t/core.sock",
		sessions     = 3,
		clients      = 2,
	}
	text, ok := _format_status_json(want, context.temp_allocator)
	testing.expect(t, ok)
	got: Status_Json
	testing.expect(t, json.unmarshal_string(text, &got, allocator = context.temp_allocator) == nil)
	testing.expect_value(t, got, want)
	testing.expect(t, _print_status(want, true))
	testing.expect(t, _print_status(want, false))

	closed: plat_ipc.Client
	_, serr := _count_sessions(&closed)
	testing.expect_value(t, serr.kind, plat_ipc.Error_Kind.Closed)
	_, cerr := _count_clients(&closed)
	testing.expect_value(t, cerr.kind, plat_ipc.Error_Kind.Closed)
}
