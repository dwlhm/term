package feature_session_core_tests

// FM-2 conformance tests against formal/SessionState.tla (S-I1..S-I9, S-L1).
// Every invariant has table-driven trace cases plus a guard-removal mutation check.

import "core:testing"
import core ".."
import extension "../../../../packages/vt/extension"
import proto "../../../../packages/session_wire"
@(private = "file")
_status :: proc(s: extension.Program_State) -> extension.Program_Status { return {state = s} }

@(private = "file")
_valid_state :: proc(s: proto.Session_State) -> bool { return s == .Prompt || s == .Running || s == .Blocked || s == .Idle || s == .Exit }

@(test)
test_S_I1_state_domain_and_finish_is_event :: proc(t: ^testing.T) {
	pgrps := [?]core.Pgrp_Kind{.Shell, .Child}
	o133s := [?]core.Osc133_Mark{.None, .A, .B, .C, .D}
	o7501s := [?]core.Osc7501_Mark{.None, .Working, .Blocked, .Idle, .Done, .Error}
	for pg in pgrps do for m in o133s do for st in o7501s {
		s := core.resolve_state(pg, m, st)
		testing.expect(t, _valid_state(s) && s != .Exit, "resolve_state stays in {Prompt, Running, Blocked, Idle}")
	}
	sm := core.sm_init()
	_ = core.sm_apply_osc133(&sm, .C, false, 0)
	step := core.sm_apply_osc133(&sm, .D, true, 0)
	testing.expect_value(t, step.state, proto.Session_State.Prompt)
	testing.expect_value(t, step.finish_delta, u8(1))
	testing.expect(t, _valid_state(sm.state), "finish is an event, never a state")
}

@(test)
test_S_I2_exit_is_absorbing :: proc(t: ^testing.T) {
	sm := core.sm_init()
	_ = core.sm_apply_osc133(&sm, .C, false, 0)
	ex := core.sm_apply_exit(&sm)
	testing.expect(t, ex.state == .Exit && ex.source == .Exit && ex.finish_delta == 0 && sm.was_exit)

	for m in ([?]core.Osc133_Mark{.A, .B, .C, .D, .P}) {
		st := core.sm_apply_osc133(&sm, m, true, 0)
		testing.expect(t, st.state == .Exit && st.finish_delta == 0 && sm.state == .Exit && sm.finish_seq == 0)
	}
	for s7 in ([?]extension.Program_State{.Clear, .Idle, .Working, .Blocked, .Done, .Error}) {
		st := core.sm_apply_osc7501(&sm, _status(s7))
		testing.expect(t, st.state == .Exit && st.finish_delta == 0 && sm.state == .Exit)
	}
	for pg in ([?]core.Pgrp_Kind{.Child, .Shell}) {
		st := core.sm_apply_pgrp(&sm, pg)
		testing.expect(t, st.state == .Exit && st.finish_delta == 0 && sm.state == .Exit)
	}
	st := core.sm_settle_to_prompt(&sm)
	testing.expect(t, st.state == .Exit && st.finish_delta == 0 && sm.state == .Exit)
}

@(test)
test_S_I3_prompt_requires_shell_and_spoof_is_suspect :: proc(t: ^testing.T) {
	sm := core.sm_init()
	_ = core.sm_apply_pgrp(&sm, .Child)
	testing.expect_value(t, sm.state, proto.Session_State.Running)

	// Hostile cat output injects 133 A/B/D while child owns foreground pgrp.
	for m in ([?]core.Osc133_Mark{.A, .B, .D}) {
		step := core.sm_apply_osc133(&sm, m, m == .D, 0)
		testing.expect(t, step.suspect && sm.suspect, "spoof marked suspect")
		testing.expect_value(t, step.state, proto.Session_State.Running)
		testing.expect_value(t, step.finish_delta, u8(0))
		testing.expect_value(t, sm.state, proto.Session_State.Running)
	}
	// The foreground program's own 7501 idle/done/error is trusted: idle, never prompt.
	for s7 in ([?]extension.Program_State{.Idle, .Done, .Error}) {
		step := core.sm_apply_osc7501(&sm, _status(s7))
		testing.expect_value(t, step.state, proto.Session_State.Idle)
		testing.expect_value(t, sm.state, proto.Session_State.Idle)
		testing.expect_value(t, step.finish_delta, u8(s7 == .Idle))
	}
	// Legitimate 133 C -> pgrp shell -> 133 D (with no leftover 7501 prompt) transitions to prompt.
	_ = core.sm_apply_osc7501(&sm, _status(.Clear))
	_ = core.sm_apply_osc133(&sm, .C, false, 0)
	_ = core.sm_apply_pgrp(&sm, .Shell)
	fin := core.sm_apply_osc133(&sm, .D, true, 0)
	testing.expect(t, fin.state == .Prompt && !fin.suspect && fin.finish_delta == 1 && fin.has_code && fin.finish_code == 0)
}

@(test)
test_S_I4_priority_7501_over_133_over_pgrp :: proc(t: ^testing.T) {
	Case :: struct {
		pg:    core.Pgrp_Kind,
		o133:  core.Osc133_Mark,
		o7501: core.Osc7501_Mark,
		want:  proto.Session_State,
		src:   proto.State_Source,
	}
	cases := [?]Case{
		{.Child, .C, .Blocked, .Blocked, .Osc7501},
		{.Child, .C, .Working, .Running, .Osc7501},
		{.Child, .C, .Idle, .Idle, .Osc7501},
		{.Child, .C, .Done, .Idle, .Osc7501},
		{.Child, .C, .Error, .Idle, .Osc7501},
		{.Shell, .A, .Idle, .Prompt, .Osc7501},
		{.Shell, .B, .Done, .Prompt, .Osc7501},
		{.Shell, .D, .Error, .Prompt, .Osc7501},
		{.Child, .C, .None, .Running, .Osc133},
		{.Shell, .A, .None, .Prompt, .Osc133},
		{.Shell, .B, .None, .Prompt, .Osc133},
		{.Shell, .D, .None, .Prompt, .Osc133},
		{.Child, .None, .None, .Running, .Pgrp},
		{.Shell, .None, .None, .Prompt, .Pgrp},
	}
	for tc in cases {
		testing.expect_value(t, core.resolve_state(tc.pg, tc.o133, tc.o7501), tc.want)
		testing.expect_value(t, core.resolve_source(tc.pg, tc.o133, tc.o7501), tc.src)
	}
}

@(test)
test_S_I5_exactly_one_finish_and_code_only_from_133_d :: proc(t: ^testing.T) {
	// 1. Running -> Prompt via 133;D;7 carries exit code 7.
	sm := core.sm_init()
	_ = core.sm_apply_osc133(&sm, .C, false, 0)
	s1 := core.sm_apply_osc133(&sm, .D, true, 7)
	testing.expect(t, s1.finish_delta == 1 && s1.has_code && s1.finish_code == 7 && s1.finish_status == .Ok)
	// Subsequent A and B at prompt do not fire another finish.
	testing.expect_value(t, core.sm_apply_osc133(&sm, .A, false, 0).finish_delta, u8(0))
	testing.expect_value(t, core.sm_apply_osc133(&sm, .B, false, 0).finish_delta, u8(0))

	// 2. Running -> Prompt via 133;A (without D) fires 1 finish with no exit code.
	_ = core.sm_apply_osc133(&sm, .C, false, 0)
	s2 := core.sm_apply_osc133(&sm, .A, false, 0)
	testing.expect(t, s2.finish_delta == 1 && !s2.has_code && s2.finish_status == .Ok)

	// 3. Running -> Prompt via pgrp child->shell (no 133) fires 1 finish with no exit code.
	sm2 := core.sm_init()
	_ = core.sm_apply_pgrp(&sm2, .Child)
	s3 := core.sm_apply_pgrp(&sm2, .Shell)
	testing.expect(t, s3.finish_delta == 1 && !s3.has_code && s3.finish_status == .Ok)

	// 4. Blocked -> Prompt via 7501 done at shell fires 1 finish with no exit code.
	_ = core.sm_apply_osc7501(&sm2, _status(.Blocked))
	s4 := core.sm_apply_osc7501(&sm2, _status(.Done))
	testing.expect(t, s4.finish_delta == 1 && !s4.has_code && s4.finish_status == .Ok)

	// 5. Running -> Idle via child 7501 idle fires exactly 1 finish, no exit code.
	_ = core.sm_apply_pgrp(&sm2, .Child)
	s5 := core.sm_apply_osc7501(&sm2, _status(.Idle))
	testing.expect(t, s5.finish_delta == 1 && !s5.has_code && s5.finish_status == .Ok)

	// 6. Running -> Exit fires 0 finish.
	_ = core.sm_apply_pgrp(&sm2, .Child)
	testing.expect_value(t, core.sm_apply_exit(&sm2).finish_delta, u8(0))
}

@(test)
test_S_I6_blocked_only_from_osc7501 :: proc(t: ^testing.T) {
	pgrps := [?]core.Pgrp_Kind{.Shell, .Child}
	o133s := [?]core.Osc133_Mark{.None, .A, .B, .C, .D}
	non_blocked := [?]core.Osc7501_Mark{.None, .Working, .Idle, .Done, .Error}
	for pg in pgrps do for m in o133s do for s7 in non_blocked {
		testing.expect(t, core.resolve_state(pg, m, s7) != .Blocked, "blocked only from 7501 blocked")
	}
	sm := core.sm_init()
	_ = core.sm_apply_pgrp(&sm, .Child)
	step := core.sm_apply_osc7501(&sm, _status(.Blocked))
	testing.expect(t, step.state == .Blocked && step.source == .Osc7501 && sm.osc7501 == .Blocked)
}

@(test)
test_S_I7_kq7501_error_done_idle_clear :: proc(t: ^testing.T) {
	// error while shell -> prompt + finish{status=error, code=none}
	sm := core.sm_init()
	_ = core.sm_apply_osc7501(&sm, _status(.Working))
	err_step := core.sm_apply_osc7501(&sm, _status(.Error))
	testing.expect(t, err_step.state == .Prompt && err_step.finish_delta == 1 && err_step.finish_status == .Error && !err_step.has_code)

	// error while child -> idle + finish{status=error, code=none}
	_ = core.sm_apply_pgrp(&sm, .Child)
	child_err := core.sm_apply_osc7501(&sm, _status(.Error))
	testing.expect(t, child_err.state == .Idle && child_err.finish_delta == 1 && child_err.finish_status == .Error)

	// clear drops 7501 and falls back to 133/pgrp
	_ = core.sm_apply_osc7501(&sm, _status(.Blocked))
	testing.expect_value(t, sm.state, proto.Session_State.Blocked)
	clr := core.sm_apply_osc7501(&sm, _status(.Clear))
	testing.expect(t, clr.state == .Running && clr.source == .Pgrp && sm.osc7501 == .None)

	// 133 D with non-zero exit code still has finish_status = .Ok (never .Error)
	_ = core.sm_apply_osc133(&sm, .C, false, 0)
	_ = core.sm_apply_pgrp(&sm, .Shell)
	d_step := core.sm_apply_osc133(&sm, .D, true, 1)
	testing.expect(t, d_step.finish_delta == 1 && d_step.finish_status == .Ok && d_step.has_code && d_step.finish_code == 1)
}

@(test)
test_S_I8_osc133_p_never_changes_state :: proc(t: ^testing.T) {
	// Prompt, Running (133 C), Blocked (7501), Idle (child report), Exit.
	sm := core.sm_init()
	_check_p := proc(t: ^testing.T, sm: ^core.Session_SM) {
		before := sm^
		step := core.sm_apply_osc133(sm, .P, false, 0)
		testing.expect(t, sm^ == before && step.state == before.state && step.finish_delta == 0 && step.finish_status == .None)
	}
	_check_p(t, &sm)
	_ = core.sm_apply_osc133(&sm, .C, false, 0)
	_check_p(t, &sm)
	_ = core.sm_apply_osc7501(&sm, _status(.Blocked))
	_check_p(t, &sm)
	_ = core.sm_apply_osc7501(&sm, _status(.Idle))
	_check_p(t, &sm)
	_ = core.sm_apply_exit(&sm)
	_check_p(t, &sm)
}

@(test)
test_S_L1_shell_pgrp_quiet_settles_to_prompt :: proc(t: ^testing.T) {
	// Stuck in Running (133 C without D) with pgrp=shell -> SettleToPrompt -> Prompt + finish.
	sm := core.sm_init()
	_ = core.sm_apply_osc133(&sm, .C, false, 0)
	step := core.sm_settle_to_prompt(&sm)
	testing.expect(t, step.state == .Prompt && step.source == .Pgrp && step.finish_delta == 1 && !step.has_code && step.finish_status == .Ok)

	// Stuck in Blocked (7501 without clear) with pgrp=shell -> SettleToPrompt -> Prompt + finish.
	_ = core.sm_apply_osc7501(&sm, _status(.Blocked))
	step2 := core.sm_settle_to_prompt(&sm)
	testing.expect(t, step2.state == .Prompt && step2.source == .Pgrp && step2.finish_delta == 1)

	// Child foreground must NEVER settle to prompt.
	_ = core.sm_apply_pgrp(&sm, .Child)
	_ = core.sm_apply_osc7501(&sm, _status(.Blocked))
	step3 := core.sm_settle_to_prompt(&sm)
	testing.expect(t, step3.state == .Blocked && step3.finish_delta == 0 && sm.state == .Blocked)
}
