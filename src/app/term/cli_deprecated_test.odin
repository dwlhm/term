package term

// Deprecated verbs migration tests (spec 14, X1–X4).

import "core:testing"

@(test)
test_X1_observe_deprecated :: proc(t: ^testing.T) {
	code := app_cli_termctl([]string{"observe", "1"})
	testing.expect_value(t, code, 1)
}

@(test)
test_X2_watch_wait_deprecated :: proc(t: ^testing.T) {
	c1 := app_cli_termctl([]string{"watch", "1"})
	testing.expect_value(t, c1, 1)

	c2 := app_cli_termctl([]string{"wait", "1"})
	testing.expect_value(t, c2, 1)
}

@(test)
test_X4_new_endpoint_deprecated :: proc(t: ^testing.T) {
	code := app_cli_termctl([]string{"new", "--endpoint", "virt"})
	testing.expect_value(t, code, 1)
}
