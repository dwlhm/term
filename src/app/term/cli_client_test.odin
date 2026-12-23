package term

import "core:testing"

import cli "../cli"
import "../testenv"

// A2 runs in a scratch session dir with a launcher that starts nothing: it must
// not open a tab in the developer's own Term, nor launch Term.app.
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

// `term attach` opens a tab; a local session in this terminal is termctl's
// (docs/SPEC.md §6): `term client attach` takes only another machine's.
@(test)
test_attach_verbs :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "attach-verbs")
	defer testenv.restore(&e)
	usage := [][]string{
		{"term", "attach"},
		{"term", "attach", "1", "2"},
		{"term", "client", "attach", "1"},
		{"term", "client", "attach", "1", "--tty"},
		{"term", "client", "attach", "ssh:host"},
		{"term", "client", "attach", "ssh:host", "1", "--bogus"},
		{"term", "client"},
		{"term", "client", "connect"},
		{"term", "client", "connect", "ssh:host", "extra"},
	}
	for argv in usage {
		handled, code := app_run_control_cli(argv)
		testing.expectf(t, handled && code == cli.EXIT_USAGE, "%v: want handled, %d; got %v %d", argv, cli.EXIT_USAGE, handled, code)
	}
	// term attach is the old form: refused, pointing to `term <session> attach`.
	handled, code := app_run_control_cli({"term", "attach", "--help"})
	testing.expect(t, handled && code == cli.EXIT_USAGE, "term attach --help")
}
