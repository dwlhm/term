package term

import "core:testing"

// A studio event names a surface by a u16 id in decimal: 65537 is not
// surface 1, and a resize with a malformed size is no event.
@(test)
test_studio_events_parse_decimal_only :: proc(t: ^testing.T) {
	for body in ([]string{"8;65537", "8;0x1", "8;+1", "8;-1", "6;18446744073709551617", "9;1;0x50;24", "9;1;80;-24"}) {
		_, ok := studio_parse_osc_body(body)
		testing.expectf(t, !ok, "%q is refused", body)
	}
	ev, ok := studio_parse_osc_body("9;3;80;24")
	testing.expect(t, ok && ev.kind == .Resize && ev.id == 3 && ev.cols == 80 && ev.rows == 24, "a plain resize parses")
}
