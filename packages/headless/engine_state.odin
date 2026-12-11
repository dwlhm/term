package headless

// The engine drives each session's state machine (FM-2, state.odin): shell
// marks (OSC 133) and program status (OSC 7501) as the model parses them,
// the foreground process group the embedder reports, the program's exit,
// and SettleToPrompt (S-L1) once a shell stays quiet. What a transition
// means for others comes out as Outputs: Finish, State_Report and
// Session_Changed. A session that is replaying output already answered
// (replaying) changes state but tells no one.

import vt_ext "../vt/extension"
import proto "../session_wire"

// STATE_SETTLE_NS: quiet time with the shell in the foreground before
// SettleToPrompt (S-L1).
STATE_SETTLE_NS :: i64(1_500_000_000)

// Finish: a command or a program's turn ended (FM-2 finish_delta).
Finish :: struct {
	session: u32,
	seq:     u32, // the session's finish_seq after it
	step:    State_Step,
}

// State_Report: the session became Blocked, Idle (an agent finished a turn)
// or ended, for whoever the embedder tells such things.
State_Report :: struct {
	session: u32,
	state:   proto.Session_State,
}

// Session_Changed: what a list of sessions shows of it changed without
// output (SettleToPrompt).
Session_Changed :: struct {
	session: u32,
}

// classify_pgrp: is the foreground process group the session's shell, or a
// program it started?
classify_pgrp :: proc(session_pid, fg_pgid: i32, fg_name: string) -> Pgrp_Kind {
	if fg_pgid > 0 && session_pid > 0 && fg_pgid != session_pid do return .Child
	if len(fg_name) > 0 && fg_name != LOGIN_PROCESS && !is_shell_process(fg_name) do return .Child
	return .Shell
}

// engine_proc_info: the embedder learned session id's foreground process
// group, its name and the working directory at now. Returns the state step
// it caused (ok = false: no such session).
engine_proc_info :: proc(e: ^Engine, id: u32, pgid: i32, name, cwd: string, now: i64) -> (step: State_Step, ok: bool) {
	s := engine_session(e, id)
	if s == nil do return {}, false
	_due(e, s, now)
	session_set_info(s, s.info.pid, pgid, name, cwd)
	had_report := s.sm.report_from_child
	step = sm_apply_pgrp(&s.sm, classify_pgrp(s.info.pid, pgid, name))
	if had_report && s.sm.pgrp == .Shell do s.program_status = {}
	_finish(e, s, step)
	_queue_answers(e)
	if !_settles(s) do s.settle_due_ns = 0
	else if s.settle_due_ns == 0 do s.settle_due_ns = now + STATE_SETTLE_NS
	return step, true
}

// _state_sink: the engine's view of a session's shell marks and program
// status (installed by engine_add).
@(private)
_state_sink :: proc(e: ^Engine) -> State_Sink {
	return {on_osc_133 = _on_osc_133, on_osc_7501 = _on_osc_7501, user = e}
}

@(private = "file")
_on_osc_133 :: proc(user: rawptr, m: ^Terminal_Model, payload: string) {
	e := (^Engine)(user)
	s := engine_session(e, m.term.session_id)
	if s == nil do return
	mark, has_code, code := parse_osc133_payload(payload)
	_finish(e, s, sm_apply_osc133(&s.sm, mark, has_code, code))
}

@(private = "file")
_on_osc_7501 :: proc(user: rawptr, m: ^Terminal_Model, status: vt_ext.Program_Status) {
	e := (^Engine)(user)
	s := engine_session(e, m.term.session_id)
	if s == nil do return
	prev_source := s.sm.source
	step := sm_apply_osc7501(&s.sm, status)
	_finish(e, s, step)
	if told := sm_notify_state(prev_source, step); told != .Prompt do _report(e, s, told)
}

// _state_printed: s printed at now; a shell in the foreground settles to
// its prompt once it stays quiet.
@(private)
_state_printed :: proc(s: ^Session, now: i64) {
	s.settle_due_ns = now + STATE_SETTLE_NS if _settles(s) else 0
}

// _state_exited: s's program ended.
@(private)
_state_exited :: proc(e: ^Engine, s: ^Session) -> State_Step {
	step := sm_apply_exit(&s.sm)
	s.settle_due_ns = 0
	_report(e, s, .Exit)
	return step
}

// _state_due: SettleToPrompt for s when its quiet time ran out by now.
@(private)
_state_due :: proc(e: ^Engine, s: ^Session, now: i64) {
	if s.settle_due_ns == 0 || now < s.settle_due_ns do return
	s.settle_due_ns = 0
	_finish(e, s, sm_settle_to_prompt(&s.sm))
	_queue_answers(e)
	append(&e.out, Session_Changed{s.term.session_id})
}

// _settles: s's shell is in the foreground but its state is not Prompt.
@(private = "file")
_settles :: proc(s: ^Session) -> bool {
	return s.sm.alive && s.sm.pgrp == .Shell && s.sm.state != .Prompt
}

// _finish tells what step means: a watch on the state it reached, and a
// Finish when it ended a command or a turn.
@(private = "file")
_finish :: proc(e: ^Engine, s: ^Session, step: State_Step) {
	if s.replaying do return
	if event, ok := state_event(step.state); ok && step.state != step.prev_state do waits_state(&e.waits, s, event, &e.answers)
	if step.finish_delta != 1 do return
	append(&e.out, Finish{session = s.term.session_id, seq = s.sm.finish_seq, step = step})
}

@(private = "file")
_report :: proc(e: ^Engine, s: ^Session, state: proto.Session_State) {
	if s.replaying do return
	append(&e.out, State_Report{session = s.term.session_id, state = state})
}
