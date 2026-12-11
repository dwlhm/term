package feature_session_core_tests

// The wire's Key and Mod (packages/session_wire) are input_encode's, value for
// value: the core turns an Act_Key into a Key_Event by value
// (core_auto_act.odin), so a key added to one list and not the other, or
// inserted instead of appended, would type another key.

import "core:fmt"
import "core:reflect"
import "core:testing"
import proto "../../../../packages/session_wire"
import ie "../../../../packages/vt/input_encode"

@(test)
test_wire_keys_are_input_encode_keys :: proc(t: ^testing.T) {
	testing.expect_value(t, len(reflect.enum_field_names(proto.Key)), len(reflect.enum_field_names(ie.Key)))
	for k in proto.Key {
		testing.expectf(t, fmt.tprint(k) == fmt.tprint(ie.Key(u8(k))), "wire Key %v is input_encode's %v", k, ie.Key(u8(k)))
	}
}

@(test)
test_wire_mods_are_input_encode_mods :: proc(t: ^testing.T) {
	testing.expect_value(t, len(reflect.enum_field_names(proto.Mod)), len(reflect.enum_field_names(ie.Mod)))
	for m in proto.Mod {
		testing.expectf(t, fmt.tprint(m) == fmt.tprint(ie.Mod(u8(m))), "wire Mod %v is input_encode's %v", m, ie.Mod(u8(m)))
	}
}
