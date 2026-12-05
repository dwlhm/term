package feature_session_core_tests

import "core:testing"
import core ".."

// OSC 133;D's exit code is a decimal i32. One that does not fit is no code
// at all: 4294967296 does not read as exit 0 (success), nor 2147483648 as a
// negative one.
@(test)
test_osc133_exit_code_parses_decimal_i32 :: proc(t: ^testing.T) {
	for p in ([]string{"D;4294967296", "D;2147483648", "D;18446744073709551616", "D;0x1", "D;+1", "D;1_0"}) {
		mark, has_code, _ := core.parse_osc133_payload(p)
		testing.expectf(t, mark == .D && !has_code, "%q carries no exit code", p)
	}
	_, has, code := core.parse_osc133_payload("D;-2147483648")
	testing.expect(t, has && code == min(i32), "the lowest i32 parses")
	_, has, code = core.parse_osc133_payload("D;127;x")
	testing.expect(t, has && code == 127, "a plain code parses")
}
