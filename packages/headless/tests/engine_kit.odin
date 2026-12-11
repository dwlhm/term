package headless_tests

// Driving an hl.Engine the way an embedder does: ask, then drain every
// output. What the program gets (To_Pty) is appended in order; the answer
// for the request is returned.

import hl ".."

// TEST_ANSWER_MAX: the largest answer these tests' embedder carries.
TEST_ANSWER_MAX :: 1 << 20

// TAKE_BATCH: outputs taken per engine_take.
@(private = "file")
TAKE_BATCH :: 8

Drained :: struct {
	answers: [dynamic]hl.Answer,
	notices: [dynamic]hl.Notice,
	runs:    int, // To_Pty outputs
	states:  [dynamic]hl.Output, // every output but To_Pty, Answer and Notice, in order
}

// drain takes every output of e: To_Pty bytes appended to to_pty (when not
// nil), answers and notices kept in d (when not nil).
drain :: proc(e: ^hl.Engine, to_pty: ^[dynamic]u8, d: ^Drained) {
	batch: [TAKE_BATCH]hl.Output
	for {
		n := hl.engine_take(e, batch[:])
		if n == 0 do return
		for o in batch[:n] {
			switch x in o {
			case hl.To_Pty:
				if to_pty != nil do append(to_pty, ..x.bytes)
				if d != nil do d.runs += 1
			case hl.Answer: if d != nil do append(&d.answers, x)
			case hl.Notice: if d != nil do append(&d.notices, x)
			case hl.Finish, hl.Session_Changed, hl.Block, hl.Frame, hl.Raw, hl.Resize_Req, hl.Signal_Req:
				if d != nil do append(&d.states, o)
			}
		}
	}
}

// ask sends from's request and returns its answer, which must come at once
// (nil = none came).
ask :: proc(e: ^hl.Engine, from: hl.Client_Id, req: hl.Request, to_pty: ^[dynamic]u8, now: i64 = 0) -> Maybe(hl.Result) {
	t := hl.engine_request(e, from, req, now)
	d := Drained{answers = make([dynamic]hl.Answer, context.temp_allocator), notices = make([dynamic]hl.Notice, context.temp_allocator)}
	drain(e, to_pty, &d)
	for a in d.answers do if a.ticket == t do return a.result
	return nil
}

// failed: the fail code of r (nil = it succeeded).
failed :: proc(r: Maybe(hl.Result)) -> Maybe(hl.Fail) {
	res := r.? or_else hl.Result(hl.Fail{})
	f, is_fail := res.(hl.Fail)
	return f if is_fail else nil
}
