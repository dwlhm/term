package headless_tests

// A title shows the home directory as "~" (the embedder names it), any
// other directory by its last element.

import "core:testing"
import hl ".."

@(test)
test_folder_name_shows_home_as_tilde :: proc(t: ^testing.T) {
	testing.expect_value(t, hl.folder_name("/Users/x", "/Users/x"), "~")
	testing.expect_value(t, hl.folder_name("/Users/x/", "/Users/x"), "~")
	testing.expect_value(t, hl.folder_name("/Users/x/project", "/Users/x"), "project")
	testing.expect_value(t, hl.folder_name("/Users/x", ""), "x")
}
