package terminal_tests

import "core:testing"
import term "../"

// An OSC number is decimal (xterm): "0x2" is not OSC 2, and a number that
// overflows does not wrap round to a real one.
@test
test_osc_number_is_decimal_only :: proc(t: ^testing.T) {
	terminal: term.Terminal
	term.terminal_init(&terminal, 4, 80)
	defer term.terminal_destroy(&terminal)

	term.terminal_feed_string(&terminal, "\x1b]0x2;hex\x07")
	term.terminal_feed_string(&terminal, "\x1b]18446744073709551618;wrapped\x07")
	term.terminal_feed_string(&terminal, "\x1b]+2;plus\x07")
	testing.expect_value(t, term.terminal_title(&terminal), "")
	term.terminal_feed_string(&terminal, "\x1b]2;plain\x07")
	testing.expect_value(t, term.terminal_title(&terminal), "plain")
}
