package headless_tests

// Input room: input that does not fit what the program's input path takes
// now is refused Busy and nothing of it is sent (the embedder would have to
// drop it on the way, after the client was told OK); input that fits is
// sent whole; no room set means no bound.

import "core:strings"
import "core:testing"
import proto "../../session_wire"
import hl ".."

@(private = "file")
RID :: 8

@(test)
test_input_that_does_not_fit_is_refused_and_not_sent :: proc(t: ^testing.T) {
	e := new(hl.Engine)
	defer free(e)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}) == .None)
	defer hl.engine_destroy(e)
	defer free_all(context.temp_allocator)
	testing.expect(t, hl.engine_add(e, RID, {cols = 40, rows = 6}, {}, {}, 0) != nil)
	big := transmute([]u8)strings.repeat("x", 1000, context.temp_allocator)
	to_pty := make([dynamic]u8, context.temp_allocator)

	_, refused := failed(ask(e, 1, proto.Send_Request{id = RID, bytes = big}, &to_pty)).?
	testing.expect(t, !refused && len(to_pty) == 1000, "no room set: no bound")

	clear(&to_pty)
	hl.engine_set_input_room(e, RID, 999)
	f, refused2 := failed(ask(e, 1, proto.Send_Request{id = RID, bytes = big}, &to_pty)).?
	testing.expect(t, refused2 && f.code == .Busy, "1000 bytes do not fit 999: Busy")
	testing.expect_value(t, len(to_pty), 0)
	_, refused3 := failed(ask(e, 1, proto.Act_Request{id = RID, kind = .Text, text = string(big)}, &to_pty)).?
	testing.expect(t, refused3 && len(to_pty) == 0, "an ACT that does not fit is refused too")

	hl.engine_set_input_room(e, RID, 1000)
	_, refused4 := failed(ask(e, 1, proto.Send_Request{id = RID, bytes = big}, &to_pty)).?
	testing.expect(t, !refused4 && len(to_pty) == 1000, "1000 bytes fit 1000: sent whole")

	// A lease's held input that does not fit is not flushed: the lease stays.
	_ = ask(e, 2, proto.Lease_Request{id = RID, owner = "bot"}, nil)
	_ = hl.engine_human_input(e, RID, big[:300])
	drain(e, nil, nil)
	hl.engine_set_input_room(e, RID, 100)
	clear(&to_pty)
	f5, refused5 := failed(ask(e, 2, hl.Lease_Release_Request{id = RID, on = true}, &to_pty)).?
	testing.expect(t, refused5 && f5.code == .Busy && len(to_pty) == 0, "the flush does not fit: refused")
	testing.expect(t, hl.lease_held(hl.engine_session(e, RID)), "and the lease stays")
}
