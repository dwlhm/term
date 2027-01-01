package headless_tests

// A session's row shows its facts: its name, the command of its running
// block, the client that leases it, whether a window shows it, and the
// clocks (elapsed since it started, quiet since it printed) at the time it
// is asked for.

import "core:testing"
import proto "../../session_wire"
import hl ".."

@(private = "file")
RID :: 3

@(test)
test_a_row_shows_the_session :: proc(t: ^testing.T) {
	e := new(hl.Engine)
	defer free(e)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}) == .None)
	defer hl.engine_destroy(e)
	defer free_all(context.temp_allocator)
	s := hl.engine_add(e, RID, {cols = 40, rows = 6}, {}, {}, 0)
	hl.session_set_name(s, "builder")
	s.started_unix = 100

	_ = hl.engine_pty_data(e, RID, transmute([]u8)string("\x1b]133;A\x07$ \x1b]133;B\x07make\x1b]133;C\x07\r\n"), 2_000_000_000)
	_ = ask(e, 7, proto.Lease_Request{id = RID, owner = "bot"}, nil, 2_000_000_000)
	_ = hl.engine_attach(e, RID, {caps = {.State_Sync}, size = {cols = 40, rows = 6}}, 2_000_000_000)

	title: [256]u8
	row := hl.session_row(s, 5_000_000_000, 130 * 1_000_000_000, "/home/x", title[:])
	testing.expect_value(t, row.id, u32(RID))
	testing.expect_value(t, row.name, "builder")
	testing.expect_value(t, row.state, proto.Session_State.Running)
	testing.expect_value(t, row.command, "make")
	testing.expect_value(t, row.controller, "bot")
	testing.expect(t, row.attached, "a window shows it")
	testing.expect_value(t, row.elapsed_s, u32(30))
	testing.expect_value(t, row.quiet_s, u32(3))
	testing.expect(t, row.working, "a command that prints is at work")

	// A program that takes the whole screen is open, and at work only when it says so.
	for c in ([?]struct{bytes: string, working: bool}{{"\x1b[?1049h", false}, {"\x1b]9;4;3\x07", true}, {"\x1b]9;4;0\x07", false}, {"\x1b[?1049l", true}}) {
		_ = hl.engine_pty_data(e, RID, transmute([]u8)c.bytes, 5_000_000_000)
		row = hl.session_row(s, 5_000_000_000, 130 * 1_000_000_000, "/home/x", title[:])
		testing.expectf(t, row.state == .Running && row.working == c.working, "after %q: %v, working %v", c.bytes, row.state, row.working)
	}
}
