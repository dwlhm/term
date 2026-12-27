package term

// term window commands: exit codes follow termctl's (src/app/cli/exit_code.odin),
// and a malformed command is refused (exit 2) before anything is sent.

import "core:testing"

import ctrl_feat "../../features/control"
import cli "../cli"

// The reply's code word, as Term.app writes it, to the exit code.
@(private = "file")
_ctl_exit_of :: proc(t: ^testing.T, word: string) -> int {
	code, known := ctrl_feat.control_err_code_parse(word)
	testing.expectf(t, known, "%q is a control error code", word)
	return app_ctl_exit_code(code)
}

@(test)
test_ctl_exit_code_follows_termctl :: proc(t: ^testing.T) {
	testing.expect_value(t, _ctl_exit_of(t, "bad_request"), 2) // ambiguous or refused, like termctl's
	testing.expect_value(t, _ctl_exit_of(t, "not_found"), 1)   // no such target, like termctl's
	testing.expect_value(t, _ctl_exit_of(t, "internal"), 1)
	testing.expect_value(t, _ctl_exit_of(t, "gui_unavailable"), 2)
	testing.expect_value(t, _ctl_exit_of(t, "timeout"), 3)
	testing.expect_value(t, _ctl_exit_of(t, "exited"), 4)
}

@(test)
test_window_usage_errors_exit_2 :: proc(t: ^testing.T) {
	cases := [?]struct{ thing: string, args: []string }{
		{"group", {}},
		{"group", {"new", "--view", "x"}},
		{"group", {"new", "--name"}},
		{"group", {"new", "extra"}},
		{"group", {"ls", "extra"}},
		{"group", {"1"}},
		{"group", {"1", "rename"}},
		{"group", {"1", "rename", "a", "b"}},
		{"group", {"1", "bogus"}},
		{"tab", {}},
		{"tab", {"1"}},
		{"tab", {"1", "move"}},
		{"tab", {"1", "move", "x"}},
		{"tab", {"1", "move", "--group"}},
		{"tab", {"1", "ungroup", "extra"}},
		{"tab", {"new", "--group"}},
		{"tab", {"new", "--bogus", "--", "sleep", "1"}},
		{"view", {"ls", "--bogus"}},
		{"app", {"quit"}},
		{"popup", {}},
		{"popup", {"bogus"}},
		{"popup", {"new", "--title"}},
		{"popup", {"new", "--bogus", "--", "sleep", "1"}},
		{"popup", {"new", "sleep"}},
		{"popup", {"ls", "extra"}},
		{"popup", {"close"}},
		{"popup", {"close", "x"}},
	}
	for c in cases {
		testing.expectf(t, app_cli_window(c.thing, c.args) == 2, "term %s %v", c.thing, c.args)
	}
}

// The old forms are refused with the new one, never read as a session name.
@(test)
test_old_window_verbs_point_to_the_new_ones :: proc(t: ^testing.T) {
	for verb in ([]string{"attach", "pane", "client"}) {
		handled, code := app_run_control_cli({"term", verb, "3"})
		testing.expectf(t, handled && code == 2, "term %s is refused", verb)
	}
}

// Every first word term handles itself is a name no session may take, so
// `term <session> …` never hides behind a verb (cli.TERM_WINDOW_VERBS).
@(test)
test_term_verbs_are_reserved_session_names :: proc(t: ^testing.T) {
	for word in ([]string{"app", "view", "group", "tab", "popup", "help", "client", "attach", "pane"}) {
		testing.expectf(t, cli.is_reserved_session_name(word), "%q is reserved", word)
	}
	for v in WINDOW_VERBS do if v.name[0] != '<' {
		testing.expectf(t, cli.is_reserved_session_name(v.name), "%q (a window verb) is reserved", v.name)
	}
	testing.expect(t, !cli.is_reserved_session_name("build"), "a plain name is free")
}

// --peer names where sessions live: for the window's own things it is
// refused, never ignored.
@(test)
test_peer_is_refused_where_no_session_is_named :: proc(t: ^testing.T) {
	cases := [?][]string{
		{"term", "--peer", "box", "view", "ls"},
		{"term", "--peer", "box", "group", "ls"},
		{"term", "--peer", "box", "app", "reload"},
		{"term", "--peer", "box", "tab", "1", "select"},
		{"term", "--peer", "box", "popup", "new", "--", "htop"},
		{"term", "--peer", "box", "popup", "ls"},
		{"term", "--peer", "box", "client", "attach", "ssh:h", "1"},
		{"term", "--peer", "box"},
		{"term", "--peer", "box", "3"},
	}
	for argv in cases {
		handled, code := app_run_control_cli(argv)
		testing.expectf(t, handled && code == cli.EXIT_USAGE, "%v: want refused (2), got %v %d", argv, handled, code)
	}
}
