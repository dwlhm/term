package term

import "core:testing"

@test
test_tab_where_abbreviate :: proc(t: ^testing.T) {
	testing.expect_value(t, tab_where_abbreviate("/Users/x/project", "/Users/x"), "~/project")
	testing.expect_value(t, tab_where_abbreviate("/Users/x", "/Users/x"), "~")
	testing.expect_value(t, tab_where_abbreviate("/Users/x/", "/Users/x"), "~")
	testing.expect_value(t, tab_where_abbreviate("/Users/x/project", "/Users/x/"), "~/project")
	testing.expect_value(t, tab_where_abbreviate("/var/log/term", "/Users/x"), "/var/log/term")
	testing.expect_value(t, tab_where_abbreviate("/Users/x2/project", "/Users/x"), "/Users/x2/project")
	testing.expect_value(t, tab_where_abbreviate("", "/Users/x"), "")
	testing.expect_value(t, tab_where_abbreviate("/Users/x/project", ""), "/Users/x/project")
}
