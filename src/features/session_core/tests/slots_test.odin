package feature_session_core_tests

// SS28 (D16, Q6): commands and other clients take at most all but one of the
// core's places; the last is kept for a window. (Dropping clients idle past
// SESSION_IDLE_MS, and keepalives sparing those that only wait, are the IPC
// package's contract: P47.)

import "core:testing"
import proto "../../session_proto"
import ipc "../../../../packages/ipc"

@(test)
test_ss28_a_window_can_join_when_commands_filled_the_rest :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	clis: [16]ipc.Client
	opened := 0
	defer for i in 0 ..< opened do ipc.client_close(&clis[i])
	for opened < len(clis) {
		if proto.session_open(&clis[opened], .Cli, false).kind != .None do break
		opened += 1
	}
	testing.expectf(t, opened == 15, "%d commands joined, want all but the window's place (15)", opened)
	v := view_open()
	testing.expect(t, v != nil, "a window still joins")
	if v != nil do view_close(v)
}
