package feature_session_core_tests

import "core:os"
import "core:testing"
import "core:time"
import client "../../session_client"
import proto "../../session_proto"

@(test)
test_client_tier_dispatch_by_argv0 :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)

	// Old flags are rejected (not handled as tiers).
	handled, code := client.client_tier_dispatch({"term", "--core"})
	testing.expect(t, !handled && code == 0, "term --core must not be handled as a tier")

	handled, code = client.client_tier_dispatch({"term", "--holder", "/tmp/h.sock"})
	testing.expect(t, !handled && code == 0, "term --holder must not be handled as a tier")

	// Path boundary must hold (cannot match arbitrary prefix without '/').
	handled, code = client.client_tier_dispatch({"notlibexec/term/core"})
	testing.expect(t, !handled && code == 0, "suffix without '/' boundary must not match")

	// Holder without socket argument returns usage error exit 2.
	handled, code = client.client_tier_dispatch({"libexec/term/holder"})
	testing.expect(t, handled && code == 2, "holder without socket must exit 2")

	handled, code = client.client_tier_dispatch({"/usr/local/libexec/term/holder"})
	testing.expect(t, handled && code == 2, "prefixed holder without socket must exit 2")

	// Core with extra argument returns usage error exit 2.
	handled, code = client.client_tier_dispatch({"/usr/local/libexec/term/core", "extra"})
	testing.expect(t, handled && code == 2, "core with extra arg must exit 2")

	// History with extra argument returns usage error exit 2.
	handled, code = client.client_tier_dispatch({"/usr/local/libexec/term/history", "extra"})
	testing.expect(t, handled && code == 2, "history with extra arg must exit 2")

	// Prefixed libexec/term/core dispatches into core_run (unusable dir exits 1 immediately, never spawns).
	saved_dir := os.get_env(proto.SESSION_DIR_ENV, context.temp_allocator)
	os.set_env(proto.SESSION_DIR_ENV, "/dev/null/tier-dispatch-test")
	defer {
		if saved_dir != "" do os.set_env(proto.SESSION_DIR_ENV, saved_dir)
		else do os.unset_env(proto.SESSION_DIR_ENV)
	}

	handled, code = client.client_tier_dispatch({"/usr/local/libexec/term/core"})
	testing.expect(t, handled && code == 1, "prefixed libexec/term/core must dispatch to core_run")
}
