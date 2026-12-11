package feature_session_core_tests

import "core:testing"
import core ".."

@test
test_core_row_command_reflects_active_block :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r), "rig_make")
	defer rig_destroy(&r)

	title_buf: [256]u8

	// 1. Idle session: command must be empty
	row0 := core.core_row_get(r.c, r.s, title_buf[:])
	testing.expect_value(t, row0.command, "")

	// 2. OSC 133 B (pre-prompt / prompt) then typing command then OSC 133 C
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;B\x07"))
	core.core_session_output(r.c, r.s, transmute([]u8)string("sleep 5"))
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;C\x07"))

	// Block is now active with source .Osc133
	testing.expect(t, r.s.sess.block.active, "block is active after 133 C")
	row1 := core.core_row_get(r.c, r.s, title_buf[:])
	testing.expect_value(t, row1.command, "sleep 5")

	// 3. OSC 133 D (finish command): block finished -> command becomes empty
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;D;0\x07"))
	row2 := core.core_row_get(r.c, r.s, title_buf[:])
	testing.expect(t, !r.s.sess.block.active, "block is inactive after 133 D")
	testing.expect_value(t, row2.command, "")
}
