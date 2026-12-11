package headless_tests

// The engine keeps its sessions: a request names one by id (an id it does
// not keep is Not_Found), an id is kept once, and what a session's model
// answers the program (DA, DSR, ...) goes back as To_Pty while it runs.

import "core:testing"
import proto "../../session_wire"
import hl ".."

@(private = "file")
KEPT :: 5

// DA1: a primary device attributes query, which the model answers.
@(private = "file")
DA1 :: "\x1b[c"

@(test)
test_engine_keeps_sessions_by_id :: proc(t: ^testing.T) {
	e := new(hl.Engine)
	defer free(e)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}) == .None)
	defer hl.engine_destroy(e)
	defer free_all(context.temp_allocator)

	testing.expect(t, hl.engine_add(e, KEPT, {cols = 10, rows = 2}, {}, {}, 0) != nil, "a new id is kept")
	testing.expect(t, hl.engine_add(e, KEPT, {cols = 10, rows = 2}, {}, {}, 0) == nil, "an id is kept once")
	testing.expect(t, hl.engine_session(e, KEPT + 1) == nil)

	f, refused := failed(ask(e, 1, proto.Read_Request{id = KEPT + 1}, nil)).?
	testing.expect(t, refused && f.code == .Not_Found, "a request for a session not kept is Not_Found")
	_, refused = failed(ask(e, 1, proto.Read_Request{id = KEPT}, nil)).?
	testing.expect(t, !refused, "a request for a kept session is answered")

	hl.engine_free(e, KEPT)
	testing.expect(t, hl.engine_session(e, KEPT) == nil, "a freed id is forgotten")
}

@(test)
test_engine_returns_model_answers_while_the_program_runs :: proc(t: ^testing.T) {
	e := new(hl.Engine)
	defer free(e)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}) == .None)
	defer hl.engine_destroy(e)
	defer free_all(context.temp_allocator)
	testing.expect(t, hl.engine_add(e, KEPT, {cols = 10, rows = 2}, {}, {}, 0) != nil)

	to_pty := make([dynamic]u8, context.temp_allocator)
	testing.expect(t, hl.engine_pty_data(e, KEPT, transmute([]u8)string(DA1), 1))
	drain(e, &to_pty, nil)
	testing.expect(t, len(to_pty) > 0, "DA1 is answered to the program")

	clear(&to_pty)
	testing.expect(t, !hl.engine_pty_data(e, KEPT + 1, transmute([]u8)string(DA1), 2), "no such session")
	_, _, _ = hl.engine_pty_exit(e, KEPT, {}, 3)
	testing.expect(t, hl.engine_pty_data(e, KEPT, transmute([]u8)string(DA1), 4))
	drain(e, &to_pty, nil)
	testing.expect_value(t, len(to_pty), 0) // nobody reads them after the program ended
}
