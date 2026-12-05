package state_sync_tests

import "core:testing"
import ss ".."

// A budget is a finite size: NaN compares false with both bounds, so a check
// written as "out of range" let it through to a u64 conversion.
@(test)
test_budget_parse_refuses_nan_and_inf :: proc(t: ^testing.T) {
	for text in ([]string{"nanKB", "NaNMB", "infKB", "-1KB"}) {
		_, err := ss.budget_parse(text)
		testing.expectf(t, err == .Bad_Budget, "%q is refused, got %v", text, err)
	}
	n, err := ss.budget_parse("1.5KB")
	testing.expect(t, err == .None && n == 1536, "a plain budget parses")
}
