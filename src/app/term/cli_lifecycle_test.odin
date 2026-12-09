package term

// CLI pre-validation tests for lifecycle verbs
// (spec 4.1–4.8, U1–U7, N3, N7, N9, A2).

import "core:testing"
import proto "../../features/session_proto"

@(test)
test_U1_unknown_verb_lists_verbs :: proc(t: ^testing.T) {
	code := app_cli_termctl([]string{"bogus_verb"})
	testing.expect_value(t, code, 2)
}

@(test)
test_U4_bad_session_ref_rejected :: proc(t: ^testing.T) {
	bad_refs := []string{"", "0", "99999999999"}
	for ref in bad_refs {
		_, err := session_ref_from_rows(nil, ref)
		testing.expectf(t, err.code != 0, "invalid ref %q rejected", ref)
	}
	_, err := session_ref_from_rows(nil, "ghost")
	testing.expect_value(t, err.msg, "no session named ghost")
	testing.expect_value(t, err.code, 1)
}

@(test)
test_N3_new_nonexistent_directory_rejected :: proc(t: ^testing.T) {
	spec: proto.Spawn_Msg
	ok := app_cli_parse_new([]string{"-d", "/nonexistent/dir/path"}, &spec)
	testing.expect(t, !ok, "nonexistent directory rejected")
}

@(test)
test_N9_new_env_without_equals_rejected :: proc(t: ^testing.T) {
	spec: proto.Spawn_Msg
	ok := app_cli_parse_new([]string{"-e", "NO_EQUALS_SIGN"}, &spec)
	testing.expect(t, !ok, "env without equals rejected")
}

@(test)
test_U5_ls_invalid_output_format_rejected :: proc(t: ^testing.T) {
	code := app_cli_session_ls([]string{"--output", "xml"})
	testing.expect_value(t, code, 1)
}

// A2 runs in a scratch session dir with a launcher that starts nothing: it must
// not open a tab in the developer's own Term, nor launch Term.app.
@(test)
test_A2_attach_no_window_fails :: proc(t: ^testing.T) {
	e := _quit_env_isolate(t, "a2")
	defer _quit_env_restore(&e)
	old_launcher := app_launcher
	defer app_launcher = old_launcher
	app_launcher = proc(_: string) -> bool { return false }

	handled, code := app_run_control_cli(
		[]string{"term", "client", "attach", "1"},
	)
	testing.expect(t, handled)
	testing.expect_value(t, code, 1)
}
