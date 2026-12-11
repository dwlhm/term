package feature_session_core_tests

// The state machine's enums (packages/headless) and the session link's
// (packages/session_wire) are one list each, value for value: the core puts
// them on the wire by value (core_wire_state.odin).

import "core:fmt"
import "core:reflect"
import "core:testing"
import hl "../../../../packages/headless"
import proto "../../../../packages/session_wire"

@(test)
test_state_enums_match_the_wire :: proc(t: ^testing.T) {
	testing.expect_value(t, len(reflect.enum_field_names(hl.Session_State)), len(reflect.enum_field_names(proto.Session_State)))
	for s in hl.Session_State do testing.expectf(t, fmt.tprint(s) == fmt.tprint(proto.Session_State(u8(s))), "state %v", s)
	testing.expect_value(t, len(reflect.enum_field_names(hl.State_Source)), len(reflect.enum_field_names(proto.State_Source)))
	for s in hl.State_Source do testing.expectf(t, fmt.tprint(s) == fmt.tprint(proto.State_Source(u8(s))), "source %v", s)
	testing.expect_value(t, len(reflect.enum_field_names(hl.Finish_Status)), len(reflect.enum_field_names(proto.Finish_Status)))
	for s in hl.Finish_Status do testing.expectf(t, fmt.tprint(s) == fmt.tprint(proto.Finish_Status(u8(s))), "finish %v", s)
}

// A session's command fits a row: the same bound on both sides.
@(test)
test_command_bound_matches_the_row :: proc(t: ^testing.T) {
	testing.expect_value(t, hl.COMMAND_MAX, proto.ROW_COMMAND_MAX)
}
