package feature_control_tests

import "core:testing"
import control ".."

// An id that overflows u64 does not wrap round to another tab, and only
// digits make a number.
@(test)
test_tab_ids_parse_decimal_only :: proc(t: ^testing.T) {
	for line in ([]string{"tab move 18446744073709551617 1", "tab move 1_0 1", "tab move +3 1", "tab move 3 18446744073709551617"}) {
		_, err := control.control_parse_request(line)
		testing.expectf(t, err != .None, "%q is refused", line)
	}
	req, err := control.control_parse_request("tab move 3 1")
	testing.expect(t, err == .None && req.tab_id == 3 && req.index == 1, "a plain move parses")
}
