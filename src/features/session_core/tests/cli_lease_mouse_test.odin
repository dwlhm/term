package feature_session_core_tests

// Integration tests for session_api lease and mouse bindings against live core+holder tiers.

import "core:testing"
import "core:time"
import api "../../session_api"
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"

@(test)
test_api_lease_blocks_other_driver_and_releases :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	id := echo_open(v, "")
	defer { view_close(v); tiers_stop(tiers) }

	c1, c2: ipc.Client
	testing.expect(t, api.api_open(&c1, false).kind == .None)
	defer ipc.client_close(&c1)
	testing.expect(t, api.api_open(&c2, false).kind == .None)
	defer ipc.client_close(&c2)

	testing.expect(t, api.api_lease(&c1, id, "termctl:test").kind == .None)

	items := []proto.Act_Batch_Item{{kind = .Text, text = "hi"}}
	_, busy_err := api.api_act_batch(&c2, id, items, 3 * time.Second)
	testing.expect_value(t, busy_err.kind, ipc.Error_Kind.Failed)
	testing.expect_value(t, proto.Fail_Code(busy_err.code), proto.Fail_Code.Busy)

	testing.expect(t, api.api_lease_mode(&c1, id, true).kind == .None)
	testing.expect(t, api.api_lease_release(&c1, id, true).kind == .None)

	_, ok_err := api.api_act_batch(&c2, id, items, 3 * time.Second)
	testing.expect_value(t, ok_err.kind, ipc.Error_Kind.None)
	testing.expect(t, echo_received(id, "hi"))
}

@(test)
test_api_act_mouse_follows_mouse_mode :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	plain := echo_open(v, "")
	sgr := echo_open(v, "\\x1b[?1000h\\x1b[?1006h")
	defer { view_close(v); tiers_stop(tiers) }

	c: ipc.Client
	testing.expect(t, api.api_open(&c, false).kind == .None)
	defer ipc.client_close(&c)

	_, unsup := api.api_act_mouse(&c, plain, {kind = 0, button = 0, col = 3, row = 2})
	testing.expect_value(t, unsup.kind, ipc.Error_Kind.Failed)
	testing.expect_value(t, proto.Fail_Code(unsup.code), proto.Fail_Code.Unsupported)

	_, press_err := api.api_act_mouse(&c, sgr, {kind = 0, button = 0, col = 3, row = 2})
	testing.expect_value(t, press_err.kind, ipc.Error_Kind.None)
	testing.expect(t, echo_received(sgr, "\x1b[<0;3;2M"))

	_, rel_err := api.api_act_mouse(&c, sgr, {kind = 1, button = 0, col = 3, row = 2})
	testing.expect_value(t, rel_err.kind, ipc.Error_Kind.None)
	testing.expect(t, echo_received(sgr, "\x1b[<0;3;2m"))

	_, wheel_err := api.api_act_mouse(&c, sgr, {kind = 3, button = 3, col = 3, row = 2})
	testing.expect_value(t, wheel_err.kind, ipc.Error_Kind.None)
	testing.expect(t, echo_received(sgr, "\x1b[<64;3;2M"))
}
