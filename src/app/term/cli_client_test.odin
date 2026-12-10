package term

import "core:testing"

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

	handled, code := app_run_control_cli({"term", "client", "attach", "1"})
	testing.expect(t, handled)
	testing.expect_value(t, code, 1)
}
