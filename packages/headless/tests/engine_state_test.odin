package headless_tests

// The engine drives FM-2 and tells what a transition means: a finished
// command is a Finish, a quiet shell settles to its prompt at its deadline
// (S-L1) as a Session_Changed, a watch on Blocked or Idle answers when the
// state becomes that, and output replayed after a restart changes the state
// but tells no one.

import "core:testing"
import proto "../../session_wire"
import hl ".."

@(private = "file")
SID :: 7

// AGENT_PGID, AGENT_NAME: a program (not the shell) in the foreground.
@(private = "file")
AGENT_PGID :: 4242

@(private = "file")
AGENT_NAME :: "agent"

@(private = "file")
_kit :: proc(t: ^testing.T) -> ^hl.Engine {
	e := new(hl.Engine)
	testing.expect(t, hl.engine_init(e, {answer_max = TEST_ANSWER_MAX}) == .None)
	testing.expect(t, hl.engine_add(e, SID, {cols = 20, rows = 4}, {}, {}, 0) != nil)
	return e
}

@(private = "file")
_done :: proc(e: ^hl.Engine) {
	hl.engine_destroy(e)
	free(e)
	free_all(context.temp_allocator)
}

// _states: the state outputs e made since the last drain.
@(private = "file")
_states :: proc(e: ^hl.Engine) -> []hl.Output {
	d := Drained{answers = make([dynamic]hl.Answer, context.temp_allocator), notices = make([dynamic]hl.Notice, context.temp_allocator), states = make([dynamic]hl.Output, context.temp_allocator)}
	drain(e, nil, &d)
	return d.states[:]
}

@(private = "file")
_feed :: proc(e: ^hl.Engine, bytes: string, now: i64) {
	_ = hl.engine_pty_data(e, SID, transmute([]u8)bytes, now)
}

@(test)
test_engine_tells_a_finished_command :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	_feed(e, "\x1b]133;A\x07$ \x1b]133;B\x07ls\r\n\x1b]133;C\x07", 1)
	testing.expect_value(t, len(_states(e)), 0)
	_feed(e, "out\r\n\x1b]133;D;3\x07", 2)
	got := _states(e) // the command's block completes first, then the Finish
	if !testing.expect_value(t, len(got), 2) do return
	b, is_block := got[0].(hl.Block)
	testing.expect(t, is_block && b.event.kind == .Complete && b.event.exit_code == 3, "the block completes")
	f, is_finish := got[1].(hl.Finish)
	testing.expect(t, is_finish && f.session == SID && f.seq == 1 && f.step.has_code && f.step.finish_code == 3, "a Finish with the command's exit code")
}

@(test)
test_engine_settles_a_quiet_shell_at_its_deadline :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	s := hl.engine_session(e, SID)
	_feed(e, "\x1b]133;C\x07", 10) // a command runs; the shell stays in the foreground
	testing.expect_value(t, s.sm.state, proto.Session_State.Running)
	due := hl.engine_next_due(e)
	testing.expect_value(t, due, 10 + hl.STATE_SETTLE_NS)
	_ = hl.engine_tick(e, due - 1)
	testing.expect_value(t, len(_states(e)), 0)
	testing.expect_value(t, s.sm.state, proto.Session_State.Running)
	_ = hl.engine_tick(e, due)
	testing.expect_value(t, s.sm.state, proto.Session_State.Prompt)
	changed := false
	for o in _states(e) do if _, is := o.(hl.Session_Changed); is do changed = true
	testing.expect(t, changed, "the settle is told")
	testing.expect_value(t, hl.engine_next_due(e), -1)
}

@(test)
test_engine_replay_changes_state_but_tells_no_one :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	s := hl.engine_session(e, SID)
	s.replaying = true
	_feed(e, "\x1b]133;C\x07\x1b]133;D;0\x07\x1b]7501;state=blocked\x07", 1)
	s.replaying = false
	testing.expect_value(t, s.sm.finish_seq, 1)
	testing.expect_value(t, s.sm.state, proto.Session_State.Blocked)
	testing.expect_value(t, len(_states(e)), 0)
}

// status_gen moves for a status that changed and came back inside one chunk
// (a second question: `wait --since` tells it from the first by this), not
// for a repeat of the same one.
@(test)
test_engine_stamps_a_status_that_came_back_in_one_chunk :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	s := hl.engine_session(e, SID)
	_feed(e, "\x1b]7501;state=blocked\x07", 1)
	first := s.status_gen
	testing.expect_value(t, first, s.gen)
	_feed(e, "\x1b]7501;state=blocked\x07", 2)
	testing.expect_value(t, s.status_gen, first)
	_feed(e, "\x1b]7501;state=working\x07\x1b]7501;state=blocked\x07", 3)
	testing.expect_value(t, s.status_gen, s.gen)
	second := s.status_gen
	_feed(e, "still asking", 4)
	testing.expect_value(t, s.status_gen, second)
}

// A watch on Blocked or Idle answers when the session's state becomes that,
// even for a moment inside one chunk of output, and at once when the
// session already is in it.
@(test)
test_engine_watch_answers_state_changes :: proc(t: ^testing.T) {
	e := _kit(t)
	defer _done(e)
	d := Drained{answers = make([dynamic]hl.Answer, context.temp_allocator)}
	blocked := hl.engine_request(e, 1, proto.Watch_Request{id = SID, events = {.Blocked}}, 1)
	drain(e, nil, &d)
	testing.expect_value(t, len(d.answers), 0)

	_feed(e, "\x1b]7501;state=blocked\x07\x1b]7501;state=working\x07", 2) // blocked for a moment only
	drain(e, nil, &d)
	if !testing.expect_value(t, len(d.answers), 1) do return
	r, is_watch := d.answers[0].result.(proto.Watch_Result)
	testing.expect(t, d.answers[0].ticket == blocked && is_watch && r.event == .Blocked, "the watch saw Blocked")

	clear(&d.answers)
	_, _ = hl.engine_proc_info(e, SID, AGENT_PGID, AGENT_NAME, "", 3) // FM-2: Idle needs a program in the foreground
	_feed(e, "\x1b]7501;state=idle\x07", 3)
	idle := hl.engine_request(e, 1, proto.Watch_Request{id = SID, events = {.Idle, .Blocked}}, 4)
	drain(e, nil, &d)
	if !testing.expect_value(t, len(d.answers), 1) do return
	r, is_watch = d.answers[0].result.(proto.Watch_Result)
	testing.expect(t, d.answers[0].ticket == idle && is_watch && r.event == .Idle, "a session already idle answers at once")
}
