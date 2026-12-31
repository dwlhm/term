package cli

// app_fail turns a failed request into termctl's exit code (docs/internal/TERMCTL_SPEC.md
// §5): 5 when the core refused it (Forbidden, Busy,
// Unsupported), 3 on a timeout, 2 with no core or a taken name, 1 for any
// other failure.

import "core:testing"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"

@(private = "file")
_failed :: proc(code: proto.Fail_Code) -> plat_ipc.Error {
	return {kind = .Failed, code = u8(code), reason = "refused in a test"}
}

@(test)
test_app_fail_maps_each_refusal_to_its_exit_code :: proc(t: ^testing.T) {
	testing.expect_value(t, app_fail(_failed(.Forbidden)), EXIT_REJECTED)
	testing.expect_value(t, app_fail(_failed(.Busy)), EXIT_REJECTED)
	testing.expect_value(t, app_fail(_failed(.Unsupported)), EXIT_REJECTED)
	testing.expect_value(t, app_fail(_failed(.Timeout)), EXIT_TIMEOUT)
	testing.expect_value(t, app_fail(_failed(.Name_Taken)), EXIT_USAGE)
	testing.expect_value(t, app_fail(_failed(.Not_Found)), EXIT_ERROR)
	testing.expect_value(t, app_fail(_failed(.Spawn_Failed)), EXIT_ERROR)
	testing.expect_value(t, app_fail({kind = .No_Server, reason = "none"}), EXIT_USAGE)
	testing.expect_value(t, app_fail({kind = .Permission_Denied, reason = "denied"}), EXIT_REJECTED)
}
