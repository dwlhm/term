package headless

// Pure session state machine: 1:1 transliteration of formal model FM-2
// (SessionState.tla: ResolveState, ResolveSource, FinishDelta, S-I1..S-I8, S-L1).

import extension "../vt/extension"
import parser "../vt/parser"
// Session_State: what a session is doing, as FM-2 resolves it.
Session_State :: enum u8 { Prompt = 1, Running, Blocked, Exit, Idle }

// State_Source: which signal decided the state.
State_Source :: enum u8 { Pgrp = 1, Osc133, Osc7501, Exit }

// Finish_Status: how the last command finished.
Finish_Status :: enum u8 { None = 0, Ok = 1, Error = 2 }

Pgrp_Kind :: enum u8 {
	Shell = 0,
	Child = 1,
}

Osc133_Mark :: enum u8 {
	None = 0,
	A,
	B,
	C,
	D,
	P,
}

Osc7501_Mark :: enum u8 {
	None = 0,
	Working,
	Blocked,
	Idle,
	Done,
	Error,
}

Session_SM :: struct {
	state:              Session_State,
	source:             State_Source,
	alive:              bool,
	was_exit:           bool,
	pgrp:               Pgrp_Kind,
	osc133:             Osc133_Mark,
	osc7501:            Osc7501_Mark,
	report:             extension.Program_Status,
	report_from_child:  bool,
	suspect:            bool,
	finish_seq:         u32,
	has_finish_code:    bool,
	last_finish_code:   i32,
	last_finish_status: Finish_Status,
}

State_Step :: struct {
	prev_state:    Session_State,
	state:         Session_State,
	source:        State_Source,
	suspect:       bool,
	finish_delta:  u8,
	has_code:      bool,
	finish_code:   i32,
	finish_status: Finish_Status,
}

sm_init :: proc() -> Session_SM {
	return {state = .Prompt, source = .Pgrp, alive = true, pgrp = .Shell}
}

@(private = "file")
_is_7501_prompt :: proc(o: Osc7501_Mark) -> bool {
	return o == .Idle || o == .Done || o == .Error
}

@(private = "file")
_is_133_prompt :: proc(o: Osc133_Mark) -> bool {
	return o == .A || o == .B || o == .D
}

resolve_state :: proc(pg: Pgrp_Kind, o133: Osc133_Mark, o7501: Osc7501_Mark) -> Session_State {
	if o7501 == .Blocked do return .Blocked
	if o7501 == .Working do return .Running
	if _is_7501_prompt(o7501) {
		if pg == .Child do return .Idle
		return .Prompt
	}
	if o133 == .C do return .Running
	if _is_133_prompt(o133) && pg == .Shell do return .Prompt
	if pg == .Child do return .Running
	return .Prompt
}

resolve_source :: proc(pg: Pgrp_Kind, o133: Osc133_Mark, o7501: Osc7501_Mark) -> State_Source {
	if o7501 == .Blocked || o7501 == .Working do return .Osc7501
	if _is_7501_prompt(o7501) do return .Osc7501
	if o133 == .C do return .Osc133
	if _is_133_prompt(o133) && pg == .Shell do return .Osc133
	return .Pgrp
}

finish_delta :: proc(old_s, new_s: Session_State) -> u8 {
	if old_s != .Running && old_s != .Blocked do return 0
	if new_s == .Prompt || new_s == .Idle do return 1
	return 0
}

@(private = "file")
_noop_step :: proc(sm: ^Session_SM) -> State_Step {
	return {prev_state = sm.state, state = sm.state, source = sm.source, suspect = sm.suspect}
}

@(private = "file")
_record_finish :: proc(sm: ^Session_SM, has_code: bool, code: i32, status: Finish_Status) {
	sm.finish_seq += 1
	sm.has_finish_code = has_code
	sm.last_finish_code = code if has_code else 0
	sm.last_finish_status = status
}

sm_apply_osc133 :: proc(sm: ^Session_SM, m: Osc133_Mark, has_code: bool, code: i32) -> State_Step {
	if sm.state == .Exit || m == .None || m == .P do return _noop_step(sm)
	if _is_133_prompt(m) && sm.pgrp == .Child {
		sm.suspect = true
		return _noop_step(sm)
	}
	next7501 := Osc7501_Mark.None if _is_133_prompt(m) else sm.osc7501
	new_s := resolve_state(sm.pgrp, m, next7501)
	new_src := resolve_source(sm.pgrp, m, next7501)
	prev := sm.state
	fd := finish_delta(prev, new_s)
	sm.osc133, sm.osc7501 = m, next7501
	if next7501 == .None {
		sm.report = {}
		sm.report_from_child = false
	}
	sm.state, sm.source, sm.suspect = new_s, new_src, false
	f_has := fd == 1 && m == .D && has_code
	f_code := code if f_has else 0
	f_st := Finish_Status.Ok if fd == 1 else Finish_Status.None
	if fd == 1 do _record_finish(sm, f_has, f_code, f_st)
	return {prev, new_s, new_src, false, fd, f_has, f_code, f_st}
}

sm_apply_osc7501 :: proc(sm: ^Session_SM, status: extension.Program_Status) -> State_Step {
	if sm.state == .Exit do return _noop_step(sm)
	st := status.state
	next7501 := _map_7501(st)
	if next7501 == .None {
		sm.report = {}
		sm.report_from_child = false
	} else {
		sm.report = status
		sm.report_from_child = sm.pgrp == .Child
	}
	next133 := Osc133_Mark.None if (_is_7501_prompt(next7501) && sm.pgrp == .Shell && sm.osc133 == .C) else sm.osc133
	new_s := resolve_state(sm.pgrp, next133, next7501)
	new_src := resolve_source(sm.pgrp, next133, next7501)
	prev := sm.state
	fd := finish_delta(prev, new_s)
	sm.osc7501, sm.osc133 = next7501, next133
	sm.state, sm.source, sm.suspect = new_s, new_src, false
	f_st := Finish_Status.None
	if fd == 1 {
		f_st = .Error if st == .Error else .Ok
		_record_finish(sm, false, 0, f_st)
	}
	return {prev, new_s, new_src, false, fd, false, 0, f_st}
}

@(private = "file")
_map_7501 :: proc(st: extension.Program_State) -> Osc7501_Mark {
	switch st {
	case .Clear:   return .None
	case .Idle:    return .Idle
	case .Working: return .Working
	case .Blocked: return .Blocked
	case .Done:    return .Done
	case .Error:   return .Error
	}
	return .None
}

sm_apply_pgrp :: proc(sm: ^Session_SM, pg: Pgrp_Kind) -> State_Step {
	if sm.state == .Exit || sm.pgrp == pg do return _noop_step(sm)
	prev := sm.state
	if pg == .Child {
		next133 := Osc133_Mark.None if _is_133_prompt(sm.osc133) else sm.osc133
		next7501 := sm.osc7501
		if !sm.report_from_child && _is_7501_prompt(next7501) do next7501 = .None
		new_s, new_src := resolve_state(.Child, next133, next7501), resolve_source(.Child, next133, next7501)
		sm.pgrp, sm.osc133, sm.osc7501 = .Child, next133, next7501
		if next7501 == .None {
			sm.report = {}
			sm.report_from_child = false
		}
		sm.state, sm.source, sm.suspect = new_s, new_src, false
		return {prev, new_s, new_src, false, 0, false, 0, .None}
	}
	new_s, new_src := resolve_state(.Shell, sm.osc133, .None), resolve_source(.Shell, sm.osc133, .None)
	fd := finish_delta(prev, new_s)
	sm.pgrp, sm.osc7501 = .Shell, .None
	sm.report, sm.report_from_child = {}, false
	sm.state, sm.source, sm.suspect = new_s, new_src, false
	f_st := Finish_Status.Ok if fd == 1 else Finish_Status.None
	if fd == 1 do _record_finish(sm, false, 0, .Ok)
	return {prev, new_s, new_src, false, fd, false, 0, f_st}
}

sm_apply_exit :: proc(sm: ^Session_SM) -> State_Step {
	if !sm.alive do return _noop_step(sm)
	prev := sm.state
	sm.alive, sm.was_exit = false, true
	sm.state, sm.source, sm.suspect = .Exit, .Exit, false
	return {prev, .Exit, .Exit, false, 0, false, 0, .None}
}

sm_settle_to_prompt :: proc(sm: ^Session_SM) -> State_Step {
	if !sm.alive || sm.pgrp != .Shell || sm.state == .Prompt do return _noop_step(sm)
	prev := sm.state
	fd := finish_delta(prev, .Prompt)
	sm.osc133, sm.osc7501 = .None, .None
	sm.report, sm.report_from_child = {}, false
	sm.state, sm.source, sm.suspect = .Prompt, .Pgrp, false
	f_st := Finish_Status.Ok if fd == 1 else Finish_Status.None
	if fd == 1 do _record_finish(sm, false, 0, .Ok)
	return {prev, .Prompt, .Pgrp, false, fd, false, 0, f_st}
}

// sm_notify_state is the --notify line a 7501 step earns, or .Prompt for none:
// blocked on entry, idle only after the program itself reported (a freshly
// started agent's first idle is silent).
sm_notify_state :: proc(prev_source: State_Source, step: State_Step) -> Session_State {
	if step.prev_state == step.state do return .Prompt
	if step.state == .Blocked do return .Blocked
	if step.state == .Idle && prev_source == .Osc7501 do return .Idle
	return .Prompt
}

// parse_osc133_payload maps a semantic-prompt mark (OSC 133, or 633 A-D) read
// as the parser reads it (parser.osc133_parse) onto the state machine's marks:
// a secondary prompt (k=s, k=c) is no new prompt (.P), I ends the prompt as B
// does, and L (fresh-line) changes no state.
parse_osc133_payload :: proc(payload: string) -> (mark: Osc133_Mark, has_code: bool, code: i32) {
	m := parser.osc133_parse(payload)
	switch m.cmd {
	case 'A', 'N':
		if m.kind == .Secondary || m.kind == .Continuation do return .P, false, 0
		return .A, false, 0
	case 'B', 'I': return .B, false, 0
	case 'C': return .C, false, 0
	case 'P': return .P, false, 0
	case 'D': return .D, m.has_code, m.code
	}
	return .None, false, 0
}
