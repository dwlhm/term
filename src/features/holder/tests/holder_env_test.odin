package feature_holder_tests

import "core:sys/posix"
import "core:testing"
import proto "../../session_proto"

@(test)
test_clean_env_request_is_honoured_and_not_passed_on :: proc(t: ^testing.T) {
	posix.setenv("HOLDER_TEST_SECRET", "x", true)
	defer posix.unsetenv("HOLDER_TEST_SECRET")
	f := fixture_start()
	c := client_connect(f.path)
	script := `printf "%s|%s|%s" "${TERM_SESSION_ENV-none}" "${HOLDER_TEST_SECRET-none}" "${MINE-none}"`
	client_spawn(c, 1, {"/bin/sh", "-c", script}, env = {proto.SESSION_ENV_CLEAN, "MINE=1"})
	i := client_wait_kind(c, proto.MSG_EXITED, 1, 3000)
	testing.expect(t, i >= 0, "EXITED")
	if i >= 0 do testing.expect_value(t, client_output(c, 1, i), "none|none|1")
	// Without the request the holder's own environment still passes.
	client_spawn(c, 2, {"/bin/sh", "-c", script}, env = {"MINE=2"})
	j := client_wait_kind(c, proto.MSG_EXITED, 2, 3000)
	testing.expect(t, j >= 0, "EXITED 2")
	if j >= 0 do testing.expect_value(t, client_output(c, 2, j), "none|x|2")
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}
