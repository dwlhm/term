package cli

// Ids, counts and deadlines on the command line and in grant files are
// decimal numbers. core:strconv wraps one that overflows round with ok = true,
// so 18446744073709551623 (2^64 + 7) would name session 7, or SIGHUP for a
// signal number of 2^64 + 1.

import "core:fmt"
import "core:testing"
import api "../../features/session_api"
import program "../../features/program"

@(test)
test_grant_deadline_refuses_overflow :: proc(t: ^testing.T) {
	for raw in ([]string{"18446744073709551617", "9223372036854775808", "-1"}) {
		src := fmt.tprintf("return term.define {{ expires_at = %s, allow = {{ observe = {{ sessions = \"any\", expiry = \"1h\" }} }} }}", raw)
		res := program.contract_eval(src, "@overflow")
		testing.expectf(t, !res.ok, "expires_at = %s must be rejected", raw)
	}
	ok_src := `return term.define { expires_at = 9223372036854775807, allow = { observe = { sessions = "any", expiry = "1h" } } }`
	res := program.contract_eval(ok_src, "@max_i64")
	testing.expect(t, res.ok && res.has_expires_at && res.expires_at == max(i64), "the largest i64 deadline parses")
}

@(test)
test_cli_ids_parse_decimal_only :: proc(t: ^testing.T) {
	for s in ([]string{"18446744073709551617", "4294967297", "+1", "0x1", "1_0"}) {
		_, ok := api.api_parse_id(s)
		testing.expectf(t, !ok, "id %q is refused", s)
		_, sig_ok := app_cli_parse_signal(s)
		testing.expectf(t, !sig_ok, "signal %q is refused", s)
		tg := _parse_target(fmt.tprintf("@e%s", s))
		testing.expectf(t, !(tg.kind == .Ref && tg.ref == 1), "target @e%s is not @e1", s)
	}
	tg := _parse_target("65537,1")
	testing.expect(t, !(tg.kind == .Pos && tg.row == 1), "row 65537 is not row 1")
	id, ok := api.api_parse_id("7")
	testing.expect(t, ok && id == 7, "a plain id parses")
	sig, sig_ok := app_cli_parse_signal("9")
	testing.expect(t, sig_ok && sig == 9, "a plain signal parses")
}
