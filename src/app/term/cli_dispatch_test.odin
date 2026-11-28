package term

// Dispatch unit tests per binary name (basename(os.args[0])):
//   termctl -> client verbs
//   termd   -> owner verbs
//   term    -> GUI + deferred verbs only (removed verbs exit 2).

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:testing"
import plat_ipc "../../platform/ipc"

@(test)
test_dispatch_term_rejects_moved_verbs :: proc(t: ^testing.T) {
	moved := [][]string{
		{"term", "session"},
		{"term", "session", "ls"},
		{"term", "session", "new"},
		{"term", "session", "whoami"},
		{"term", "session", "kill", "1"},
		{"term", "session", "read", "1"},
		{"term", "client", "ls"},
		{"term", "client", "kick", "1"},
		{"term", "client", "detach", "1"},
		{"term", "run", "foo.lua"},
		{"term", "program", "ls"},
		{"term", "skill", "show"},
		{"term", "studio"},
		{"term", "top"},
		{"term", "kill"},
	}
	for argv in moved {
		handled, code := app_run_control_cli(argv)
		testing.expectf(t, handled && code == 2, "%v: want handled=true code=2, got %v %d", argv, handled, code)
	}
}

@(test)
test_dispatch_term_gui_and_deferred_help :: proc(t: ^testing.T) {
	gui_args := [][]string{
		{"term"},
		{"/Applications/Term.app/Contents/MacOS/term", "-e", "ls"},
		{"term", "--blur"},
		{"term", "-psn_0_12345"},
	}
	for argv in gui_args {
		handled, _ := app_run_control_cli(argv)
		testing.expectf(t, !handled, "%v should continue to GUI", argv)
	}

	helps := [][]string{
		{"term", "--help"},
		{"term", "show", "--help"},
		{"term", "split", "--help"},
		{"term", "tab", "--help"},
		{"term", "quit", "--help"},
		{"term", "session", "--help"},
		{"term", "session", "attach", "--help"},
		{"term", "client", "--help"},
		{"term", "transport", "--help"},
	}
	for argv in helps {
		handled, code := app_run_control_cli(argv)
		testing.expectf(t, handled && code == 0, "%v: want handled=true code=0, got %v %d", argv, handled, code)
	}
}

@(test)
test_dispatch_termctl_by_basename :: proc(t: ^testing.T) {
	ok_cases := [][]string{
		{"termctl", "--help"},
		{"/usr/local/bin/termctl", "ls", "--help"},
		{"/Applications/Term.app/Contents/MacOS/termctl", "help", "new"},
		{"termctl", "run", "--help"},
		{"termctl", "program", "--help"},
		{"termctl", "skill", "--help"},
		{"termctl", "studio", "--help"},
		{"termctl", "tell", "--help"},
		{"termctl", "queue", "--help"},
		{"termctl", "--version"},
	}
	for argv in ok_cases {
		handled, code := app_run_control_cli(argv)
		testing.expectf(t, handled && code == 0, "%v: want handled=true code=0, got %v %d", argv, handled, code)
	}

	bad_cases := [][]string{
		{"termctl"},
		{"/usr/local/bin/termctl", "top"},
		{"termctl", "attach", "1"},
		{"termctl", "show"},
		{"termctl", "split", "right"},
		{"termctl", "tab"},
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
	for argv in bad_cases {
		handled, code := app_run_control_cli(argv)
		testing.expectf(t, handled && code == 2, "%v: want handled=true code=2, got %v %d", argv, handled, code)
	}
}

@(test)
test_dispatch_termd_by_basename :: proc(t: ^testing.T) {
	ok_cases := [][]string{
		{"termd", "--help"},
		{"/usr/local/bin/termd", "status", "--help"},
		{"/Applications/Term.app/Contents/MacOS/termd", "stop", "--help"},
		{"termd", "grant", "--help"},
		{"termd", "kick", "--help"},
		{"termd", "--version"},
	}
	for argv in ok_cases {
		handled, code := app_run_control_cli(argv)
		testing.expectf(t, handled && code == 0, "%v: want handled=true code=0, got %v %d", argv, handled, code)
	}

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
	for argv in bad_cases {
		handled, code := app_run_control_cli(argv)
		testing.expectf(t, handled && code == 2, "%v: want handled=true code=2, got %v %d", argv, handled, code)
	}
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

	handled, code := app_run_control_cli([]string{"termd", "status"})
	testing.expect(t, handled)
	testing.expect_value(t, code, 2)

	h2, c2 := app_run_control_cli([]string{"termd", "status", "--json"})
	testing.expect(t, h2)
	testing.expect_value(t, c2, 2)

	sock, _ := filepath.join({dir, "core.sock"}, context.temp_allocator)
	testing.expect(t, !os.exists(sock), "termd status must not auto-spawn core")
}

@(test)
test_termd_status_json_and_errors :: proc(t: ^testing.T) {
	want := Status_Json{
		running      = true,
		version      = "2.1.1",
		link_version = "0.6.0",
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
