package cli

import "core:testing"
import "core:time"

// Numbers a user or agent passes on the command line are finite: NaN
// compares false with every bound, so a check written as "out of range" let
// it through (a NaN timeout once became u32(NaN)).
@(test)
test_cli_numbers_refuse_nan_and_inf :: proc(t: ^testing.T) {
	for s in ([]string{"nans", "NaNs", "infs", "-1s"}) {
		_, ok := app_parse_duration(s)
		testing.expectf(t, !ok, "duration %q is refused", s)
	}
	d, ok := app_parse_duration("1.5s")
	testing.expect(t, ok && d == 1500 * time.Millisecond, "a plain duration in seconds parses")
}
