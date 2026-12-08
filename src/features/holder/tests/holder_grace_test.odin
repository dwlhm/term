package feature_holder_tests

// TERM_HOLDER_GRACE_MS shortens how long a holder stays once it is alone
// again; it never shortens the wait for its first core. With 100 ms a holder
// started on a loaded machine exited before the core it waited for linked.

import "core:os"
import "core:testing"
import holder ".."

@(test)
test_grace_override_spares_the_wait_for_the_first_core :: proc(t: ^testing.T) {
	os.set_env("TERM_HOLDER_GRACE_MS", "100") // fixture_start sets its own
	ms :: proc(n: i64) -> i64 { return n * 1_000_000 }
	h := new(holder.Holder)
	defer free(h)
	holder._supervisor_init(&h.sup, ms(1000))
	testing.expect_value(t, holder._supervise_deadline(h, ms(1000)), ms(1000 + holder.HOLDER_GRACE_MS))
	holder._supervisor_linked(&h.sup)
	holder._supervisor_unlinked(&h.sup, ms(5000))
	testing.expect_value(t, holder._supervise_deadline(h, ms(5000)), ms(5000 + 100))
}
