package headless_tests

// SIGNAL and SESSION_SIZE: a second interrupt within SIGINT_THROTTLE_NS is
// answered but not sent; another client's lease refuses both; a client
// sizes only a session no window shows.

import "core:testing"
import proto "../../session_wire"
import ss "../../state_sync"
import hl ".."

@(private = "file")
SIG_ID :: 6

@(private = "file")
TEST_SIGINT :: i32(2) // any number: the engine takes the platform's from its config

@(private = "file")
_kit :: proc(t: ^testing.T) -> ^hl.Engine {
	e := new(hl.Engine)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX, interrupt_signal = TEST_SIGINT}) == .None)
	testing.expect(t, hl.engine_add(e, SIG_ID, {cols = 40, rows = 10}, {}, {}, 0) != nil)
	return e
}

@(private = "file")
_signals :: proc(e: ^hl.Engine, from: hl.Client_Id, signal: i32, now: i64) -> (sent: int, code: Maybe(proto.Fail_Code)) {
	t := hl.engine_request(e, from, proto.Signal_Request{id = SIG_ID, signal = signal}, now)
	d := Drained{answers = make([dynamic]hl.Answer, context.temp_allocator), notices = make([dynamic]hl.Notice, context.temp_allocator), states = make([dynamic]hl.Output, context.temp_allocator)}
	drain(e, nil, &d)
	for o in d.states do if _, is := o.(hl.Signal_Req); is do sent += 1
	for a in d.answers do if a.ticket == t do if f, is := a.result.(hl.Fail); is do code = f.code
	return
}

@(test)
test_an_interrupt_is_throttled_and_a_lease_refuses_signals :: proc(t: ^testing.T) {
	e := _kit(t)
	defer { hl.engine_destroy(e); free(e); free_all(context.temp_allocator) }
	n, _ := _signals(e, 1, TEST_SIGINT, 1_000_000_000)
	testing.expect_value(t, n, 1)
	n, _ = _signals(e, 1, TEST_SIGINT, 1_000_000_000 + hl.SIGINT_THROTTLE_NS - 1)
	testing.expect_value(t, n, 0) // too soon: answered, not sent
	n, _ = _signals(e, 1, TEST_SIGINT, 1_000_000_000 + hl.SIGINT_THROTTLE_NS)
	testing.expect_value(t, n, 1)
	n, _ = _signals(e, 1, 15, 1_000_000_000 + hl.SIGINT_THROTTLE_NS) // another signal is never throttled
	testing.expect_value(t, n, 1)
	_, code := _signals(e, 1, hl.SIGNAL_MAX + 1, 0)
	testing.expect_value(t, code, proto.Fail_Code.Bad_Request)

	_ = ask(e, 2, proto.Lease_Request{id = SIG_ID, owner = "bot"}, nil)
	n, code = _signals(e, 1, 15, 5_000_000_000)
	testing.expect(t, n == 0 && code == .Busy, "another client's lease refuses a signal")
}

@(test)
test_a_client_sizes_only_a_session_no_window_shows :: proc(t: ^testing.T) {
	e := _kit(t)
	defer { hl.engine_destroy(e); free(e); free_all(context.temp_allocator) }
	s := hl.engine_session(e, SIG_ID)
	_, refused := failed(ask(e, 1, proto.Size_Request{id = SIG_ID, size = {cols = 70, rows = 20}}, nil)).?
	testing.expect(t, !refused && s.term.cols == 70, "a session nobody shows takes the client's size")
	_ = hl.engine_attach(e, SIG_ID, {caps = {.State_Sync}, size = {cols = 50, rows = 10}}, 1)
	f, refused2 := failed(ask(e, 1, proto.Size_Request{id = SIG_ID, size = {cols = 90, rows = 20}}, nil)).?
	testing.expect(t, refused2 && f.code == .Busy && s.term.cols == 50, "a window leads the size")
	_ = ss.Caps{}
}
