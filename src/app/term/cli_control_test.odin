package term

// `term <verb>` dispatch: GUI flags start the window; session and owner verbs
// belong to termctl and termd and exit 2 here; layout verbs have their help.

import "core:testing"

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
		{"term", "client", "--help"},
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
