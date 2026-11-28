package term

// termctl group / tab move --group: exit codes and usage errors follow command-catalog.md rows 28-33.

import "core:testing"

@(test)
test_ctl_exit_code_follows_catalog :: proc(t: ^testing.T) {
	testing.expect_value(t, app_ctl_exit_code("bad_request"), 1)
	testing.expect_value(t, app_ctl_exit_code("not_found"), 1)
	testing.expect_value(t, app_ctl_exit_code("internal"), 1)
	testing.expect_value(t, app_ctl_exit_code("gui_unavailable"), 2)
	testing.expect_value(t, app_ctl_exit_code("timeout"), 3)
	testing.expect_value(t, app_ctl_exit_code("exited"), 4)
	testing.expect_value(t, app_ctl_exit_code("forbidden"), 5)
	testing.expect_value(t, app_ctl_exit_code("busy"), 5)
}

@(test)
test_group_usage_errors_exit_2 :: proc(t: ^testing.T) {
	cases := [?][]string{
		{},
		{"bogus"},
		{"new", "--view", "x"},
		{"new", "--name"},
		{"new", "--name", "two words"},
		{"new", "extra"},
		{"ls", "extra"},
		{"rename", "1"},
		{"rename", "1", "two words"},
		{"rename", "1", "a", "b"},
		{"close"},
		{"close", "1", "2"},
	}
	for c in cases {
		testing.expect_value(t, app_cli_group(c), 2)
	}
}

@(test)
test_tab_move_and_new_usage_errors_exit_2 :: proc(t: ^testing.T) {
	cases := [?][]string{
		{"move", "1"},
		{"move", "x", "--ungroup"},
		{"move", "1", "--group"},
		{"move", "1", "--group", "two words"},
		{"move", "1", "--ungroup", "extra"},
		{"new", "--group"},
		{"new", "--group", "two words", "--", "sleep", "1"},
	}
	for c in cases {
		testing.expect_value(t, app_cli_tab(c), 2)
	}
}
