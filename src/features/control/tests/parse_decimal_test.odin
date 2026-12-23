package feature_control_tests

import "core:testing"
import control ".."

// An id that overflows u32 does not wrap round to another session, and only
// digits make a number.
@(test)
test_tab_ids_parse_decimal_only :: proc(t: ^testing.T) {
	for line in ([]string{"session 18446744073709551617 focus", "session 1_0 focus", "session +3 focus", "tab 3 move 18446744073709551617", "tab 3 move +1", "tab 3 move 1_0"}) {
		_, err := control.control_parse_request(line)
		testing.expectf(t, err != .None, "%q is refused", line)
	}
	req, err := control.control_parse_request("tab 3 move 1")
	testing.expect(t, err == .None && req.tab == "3" && req.index == 1, "a plain move parses")
}
