package feature_session_core

// The state machine's enums (packages/headless) on the session link: the same
// values (state_parity_test), named apart so headless knows no wire.

import hl "../../../packages/headless"
import proto "../../../packages/session_wire"

wire_state :: proc(s: hl.Session_State) -> proto.Session_State {
	return proto.Session_State(u8(s))
}

wire_source :: proc(s: hl.State_Source) -> proto.State_Source {
	return proto.State_Source(u8(s))
}

wire_finish :: proc(s: hl.Finish_Status) -> proto.Finish_Status {
	return proto.Finish_Status(u8(s))
}
