package host_headless_tests

// Verifies src/adapters/host/headless.register() binds a working wait driver
// on the host OS without leaking any OS-specific code into the caller.

import "core:testing"
import "core:time"
import wait "../../../../../packages/wait"
import headless ".."

@(test)
test_headless_register_enables_wait_poll_set :: proc(t: ^testing.T) {
	headless.register()

	set: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set, 4), wait.Error.None) do return
	defer wait.destroy(&set)

	wait.poke(&set)
	wait.wait(&set, time.tick_now()._nsec + 1_000_000_000)
	testing.expect(t, wait.woken(&set), "poked set must report woken")
	testing.expect(t, !wait.woken(&set), "woken must be true only once")
}
