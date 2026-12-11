package feature_session_api_tests

import "core:testing"
import api ".."
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"

@(test)
test_api_types :: proc(t: ^testing.T) {
	// The API compiles and speaks ipc's and session_wire's types.
	ls: proc(c: ^ipc.Client, allocator: type_of(context.allocator), timeout: type_of(api.DEFAULT_TIMEOUT)) -> ([]proto.Session_Row, ipc.Error) = api.api_ls
	testing.expect(t, ls != nil)
}
