package term

// `term <verb>` dispatch: GUI flags start the window; session and owner verbs
// belong to termctl and termd and exit 2 here; layout verbs have their help.

import "core:testing"

import cli "../cli"
import "../testenv"

// A2 runs in a scratch session dir with a launcher that starts nothing: the
// old form must not open a tab in the developer's own Term, nor launch Term.app.
@(test)
test_A2_attach_no_window_fails :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "a2")
	defer testenv.restore(&e)
	old_launcher := app_launcher
	defer app_launcher = old_launcher
	app_launcher = proc(_: string) -> bool { return false }

	handled, code := app_run_control_cli({"term", "attach", "1"})
	testing.expect(t, handled)
	testing.expect_value(t, code, cli.EXIT_USAGE)
}

@(test)
test_dispatch_term_rejects_moved_verbs :: proc(t: ^testing.T) {
	moved := [][]string{
		{"term", "attach"},
		{"term", "attach", "1", "2"},
		{"term", "attach", "--help"},
		// term client attach|connect went with R10b: termbridge links the
		// machines and term --peer shows the other's sessions.
		{"term", "client"},
		{"term", "client", "--help"},
		{"term", "client", "attach", "ssh:host", "1"},
		{"term", "client", "attach", "ssh:host", "1", "--tty"},
		{"term", "client", "connect", "ssh:host"},
		{"term", "client", "connect", "ssh:host", "--", "sh"},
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
		{"term", "help", "ls"},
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
		{"term", "help", "tab"},
		{"term", "help", "app"},
		{"term", "help", "<session>"},
		{"term", "3", "--help"},
		{"term", "view", "--help"},
		{"term", "group", "--help"},
		{"term", "tab", "--help"},
		{"term", "app", "-h"},
	}
	for argv in helps {
		handled, code := app_run_control_cli(argv)
		testing.expectf(t, handled && code == 0, "%v: want handled=true code=0, got %v %d", argv, handled, code)
	}
	// term transport went with termbridge (R10a): an unknown command now.
	handled, code := app_run_control_cli({"term", "transport", "stdio"})
	testing.expectf(t, handled && code == 2, "term transport: want handled=true code=2, got %v %d", handled, code)
}
