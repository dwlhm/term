package headless_tests

// Handover: a snapshot from one engine rebuilds the same screen in the next
// one; the tail printed since is replayed, and its replies reach the
// program only after a planned handover (nobody answered them); a replay
// tells viewers nothing but a new epoch.

import "core:strings"
import "core:testing"
import proto "../../session_wire"
import hl ".."

@(private = "file")
HID :: 2

@(private = "file")
_engine :: proc(t: ^testing.T) -> ^hl.Engine {
	e := new(hl.Engine)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}) == .None)
	testing.expect(t, hl.engine_add(e, HID, {cols = 30, rows = 5}, {}, {}, 0) != nil)
	return e
}

@(private = "file")
_screen :: proc(e: ^hl.Engine) -> string {
	r, ok := ask(e, 1, proto.Read_Request{id = HID}, nil).?
	if !ok do return ""
	return strings.clone(r.(hl.Read_Text).text, context.temp_allocator)
}

@(test)
test_a_snapshot_rebuilds_the_screen :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	old := _engine(t)
	_ = hl.engine_pty_data(old, HID, transmute([]u8)string("\x1b]133;A\x07$ ls\r\nfile-a  file-b\r\n$ "), 1)
	snap := make([dynamic]u8, context.temp_allocator)
	testing.expect(t, hl.engine_snapshot(old, HID, &snap))
	want := _screen(old)
	hl.engine_destroy(old)
	free(old)

	for answer in ([]bool{true, false}) {
		e := _engine(t)
		defer { hl.engine_destroy(e); free(e) }
		tail := "\x1b[c" // printed after the snapshot: a query nobody answered
		hl.engine_replay(e, HID, snap[:], transmute([]u8)tail, answer)
		to_pty := make([dynamic]u8, context.temp_allocator)
		d := Drained{answers = make([dynamic]hl.Answer, context.temp_allocator), notices = make([dynamic]hl.Notice, context.temp_allocator), states = make([dynamic]hl.Output, context.temp_allocator)}
		drain(e, &to_pty, &d)
		testing.expectf(t, (len(to_pty) > 0) == answer, "the tail's reply reaches the program only after a planned handover (answer=%v, %d bytes)", answer, len(to_pty))
		testing.expectf(t, len(d.states) == 0, "a replay tells viewers nothing (%d outputs)", len(d.states))
		testing.expect_value(t, _screen(e), want)
	}
}
