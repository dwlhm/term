package headless_tests

// Every request gets exactly one answer, under its own ticket, for the
// client that asked: at once, or (a wait) when its condition holds, its
// deadline passes or its session ends. Two clients send a seeded random mix
// of every request kind while the program prints and time passes; then the
// program ends, and every ticket must have been answered once.

import "core:math/rand"
import "core:testing"
import terminal "../../vt"
import proto "../../session_wire"
import hl ".."

@(private = "file")
ANSWER_SEED :: 0x5EED_00A1

@(private = "file")
ANSWER_STEPS :: 2000

@(private = "file")
ANSWER_SESSION :: 3

@(private = "file")
STEP_NS :: i64(5_000_000)

@(private = "file")
WAIT_TIMEOUT_MS :: 40

@(test)
test_every_request_is_answered_once :: proc(t: ^testing.T) {
	s := new(hl.Session)
	defer free(s)
	hl.session_init(s, {cols = 20, rows = 4}, ANSWER_SESSION, {}, {}, context.allocator)
	defer hl.session_destroy(s)
	e := new(hl.Engine)
	defer free(e)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}) == .None)
	defer hl.engine_destroy(e)
	defer free_all(context.temp_allocator)

	asked := make(map[hl.Ticket]hl.Client_Id, context.temp_allocator)
	answered := make(map[hl.Ticket]int, context.temp_allocator)
	d := Drained{answers = make([dynamic]hl.Answer, context.temp_allocator), notices = make([dynamic]hl.Notice, context.temp_allocator)}
	rand.reset(ANSWER_SEED)
	now := i64(0)
	for _ in 0 ..< ANSWER_STEPS {
		now += STEP_NS
		hl.engine_due(e, s, now, false)
		if rand.int_max(4) == 0 {
			terminal.terminal_feed_string(&s.term, "x")
			hl.engine_printed(e, s, now, false)
		}
		from := hl.Client_Id(1 + rand.int_max(2))
		ticket := hl.engine_request(e, s, from, _random_request(), now, false)
		testing.expect(t, ticket not_in asked, "a ticket is never handed out twice")
		asked[ticket] = from
		_tally(t, e, &d, asked, &answered)
	}
	s.exit = proto.Exit_Msg{}
	_ = hl.engine_exited(e, s)
	_tally(t, e, &d, asked, &answered)
	for tk in asked do testing.expectf(t, answered[tk] == 1, "ticket %d answered %d times", tk, answered[tk])
}

// _tally counts the answers e has made since the last call.
@(private = "file")
_tally :: proc(t: ^testing.T, e: ^hl.Engine, d: ^Drained, asked: map[hl.Ticket]hl.Client_Id, answered: ^map[hl.Ticket]int) {
	clear(&d.answers)
	drain(e, nil, d)
	for a in d.answers {
		from, known := asked[a.ticket]
		testing.expectf(t, known && from == a.from, "answer %d goes to the client that asked", a.ticket)
		testing.expect_value(t, a.session, u32(ANSWER_SESSION))
		answered[a.ticket] += 1
	}
}

@(private = "file")
_random_request :: proc() -> hl.Request {
	id := u32(ANSWER_SESSION)
	switch rand.int_max(10) {
	case 0: return proto.Read_Request{id = id, last = rand.int_max(2) == 0}
	case 1: return proto.Snapshot_Request{id = id, since = -1}
	case 2: return hl.Elements_Request{id}
	case 3: return proto.Send_Request{id = id, bytes = transmute([]u8)string("ls\r")}
	case 4: return proto.Act_Request{id = id, kind = .Text, text = "hi"}
	case 5: return proto.Settle_Request{id = id, since = 0, quiet_ms = 1, timeout_ms = u32(rand.int_max(2)) * WAIT_TIMEOUT_MS}
	case 6: return proto.Watch_Request{id = id, events = {.Prompt, .Exit}, timeout_ms = u32(rand.int_max(2)) * WAIT_TIMEOUT_MS}
	case 7: return proto.Lease_Request{id = id, owner = "auto"}
	case 8: return hl.Lease_Release_Request{id = id, on = rand.int_max(2) == 0}
	}
	return hl.Lease_Mode_Request{id = id, on = true}
}
