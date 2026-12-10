package term

// The GUI wheel decides view vs program with ie.wheel_route, the table the
// core's termctl mouse scroll uses; Shift on the main screen is the GUI's own
// selection override.

import "core:testing"
import ie "../../../packages/vt/input_encode"

@(test)
test_wheel_to_program_follows_the_shared_route :: proc(t: ^testing.T) {
	Case :: struct { m: ie.Wheel_Modes, shift, want: bool }
	cases := []Case{
		{{.None, false, true}, false, false},   // main screen: the view scrolls
		{{.Normal, false, true}, false, true},  // tracking: a wheel report
		{{.Normal, false, true}, true, false},  // Shift on the main screen: the view
		{{.Normal, true, true}, true, true},    // Shift on the alternate screen: still the program
		{{.None, true, true}, false, true},     // ?1007: cursor keys
		{{.None, true, false}, false, true},    // ?1007 l: the core sends nothing
	}
	for c in cases {
		testing.expectf(t, mouse_protocol_wheel_to_program(c.m, c.shift) == c.want, "%v", c)
	}
}
