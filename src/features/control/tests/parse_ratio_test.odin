package feature_control_tests

import "core:testing"
import control ".."

// A split ratio lies strictly between 0 and 1. NaN compares false with
// both bounds, so a check written as "out of range" let it through.
@(test)
test_pane_split_ratio_refuses_nan_and_inf :: proc(t: ^testing.T) {
	for line in ([]string{"pane split --ratio nan", "pane split --ratio -nan", "pane split --ratio inf", "pane split --ratio 0", "pane split --ratio 1"}) {
		_, err := control.control_parse_request(line)
		testing.expectf(t, err == .Bad_Arg, "%q is refused, got %v", line, err)
	}
	req, err := control.control_parse_request("pane split --ratio 0.25")
	testing.expect(t, err == .None && req.ratio == 0.25, "a ratio inside (0, 1) parses")
}
