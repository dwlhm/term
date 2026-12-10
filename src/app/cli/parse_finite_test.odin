package cli

import "core:testing"

// Numbers a user or agent passes on the command line are finite: NaN
// compares false with every bound, so a check written as "out of range" let
// it through (a NaN timeout became u32(NaN), a NaN opacity reached clamp).
@(test)
test_cli_numbers_refuse_nan_and_inf :: proc(t: ^testing.T) {
	for s in ([]string{"nan", "NaN", "inf", "-1"}) {
		_, ok := _queue_parse_timeout_ms(s)
		testing.expectf(t, !ok, "timeout %q is refused", s)
	}
	ms, ok := _queue_parse_timeout_ms("1.5")
	testing.expect(t, ok && ms == 1500, "a plain timeout in seconds parses")
}
