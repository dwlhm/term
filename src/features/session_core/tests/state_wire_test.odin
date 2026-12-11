package feature_session_core_tests

// End-to-end wire conformance tests for FM-2 through Core (Rig):
// hostile OSC 133 A injection via PTY bytes, multi-OSC chunk MSG_FINISH,
// OSC 7501 error/clear, 133 P noop, and SettleToPrompt deadline firing.

import "core:testing"
import "core:time"
import core ".."
import extension "../../../../packages/vt/extension"
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"
import hl "../../../../packages/headless"
import codec "../../../../packages/ipc/codec"

@(private = "file")
_drain_finishes :: proc(r: ^Rig, peer_idx: int, out: ^[dynamic]proto.Finish_Event) {
	for {
		rig_pump(r)
		ev, err := ipc.client_poll(&r.peers[peer_idx], 20 * time.Millisecond, r.ready[0])
		if err.kind != .None || ev == nil do break
		if notice, ok := ev.(ipc.Notice); ok && notice.kind == proto.MSG_FINISH {
			rd := codec.wire_reader(notice.body)
			if fe := proto.dec_finish_event(&rd); codec.wr_done(&rd) do append(out, fe)
		}
	}
}

@(test)
test_S_I3_wire_cat_fake_133a_while_child_foreground :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	r.s.sess.info.pid = 100
	core.core_session_proc_info(r.c, r.s, {pgid = 200, name = "sleep"})
	testing.expect_value(t, r.s.sess.sm.state, proto.Session_State.Running)

	// Hostile child output prints OSC 133;A (fake prompt).
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;A\x07"))
	title_buf: [64]u8
	row := core.core_row_get(r.c, r.s, title_buf[:])
	testing.expect_value(t, row.state, proto.Session_State.Running)
	testing.expect_value(t, row.source, proto.State_Source.Pgrp)
	testing.expect(t, row.suspect, "fake 133 A recorded as suspect")
	testing.expect_value(t, row.finish_seq, u32(0))
}

@(test)
test_S_I5_wire_single_finish_notice_in_multi_osc_chunk :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	r.s.sess.info.pid = 100
	core.core_session_proc_info(r.c, r.s, {pgid = 100, name = "bash"})
	finishes := make([dynamic]proto.Finish_Event, context.temp_allocator)
	_drain_finishes(&r, 0, &finishes)
	clear(&finishes)

	// Fast command: C + D;5 + A + B in one PTY output chunk emits exactly 1 MSG_FINISH.
	chunk := "\x1b]133;C\x07out\n\x1b]133;D;5\x07\x1b]133;A\x07$ \x1b]133;B\x07"
	core.core_session_output(r.c, r.s, transmute([]u8)chunk)
	_drain_finishes(&r, 0, &finishes)
	testing.expect_value(t, len(finishes), 1)
	if len(finishes) == 1 {
		testing.expect(t, finishes[0].id == 1 && finishes[0].seq == 1 && finishes[0].has_code && finishes[0].exit_code == 5 && finishes[0].status == .Ok)
	}
	title_buf: [64]u8
	row := core.core_row_get(r.c, r.s, title_buf[:])
	testing.expect(t, row.state == .Prompt && row.source == .Osc133 && !row.suspect && row.finish_seq == 1 && row.has_finish_code && row.finish_code == 5)
}

@(test)
test_S_I7_S_I8_S_L1_wire_7501_and_133p_and_settle :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	r.s.sess.info.pid = 100
	core.core_session_proc_info(r.c, r.s, {pgid = 100, name = "bash"})
	finishes := make([dynamic]proto.Finish_Event, context.temp_allocator)
	_drain_finishes(&r, 0, &finishes)
	clear(&finishes)

	// 7501 working -> 133 P (must be noop) -> 7501 error (prompt + finish error, no code).
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]7501;state=working\x07"))
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;P\x07"))
	testing.expect_value(t, r.s.sess.sm.state, proto.Session_State.Running)
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]7501;state=error\x07"))
	_drain_finishes(&r, 0, &finishes)
	testing.expect_value(t, r.s.sess.sm.state, proto.Session_State.Prompt)
	testing.expect_value(t, len(finishes), 1)
	if len(finishes) == 1 {
		testing.expect(t, finishes[0].status == .Error && !finishes[0].has_code)
	}

	// Stuck 133 C (after 7501 clear) with pgrp=shell settles to prompt once deadline expires (S-L1).
	clear(&finishes)
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]7501;state=clear\x07\x1b]133;C\x07"))
	testing.expect(t, r.s.sess.sm.state == .Running && r.s.state_settle_due_ns > 0)
	core.core_state_settle_due(r.c, r.s.state_settle_due_ns)
	_drain_finishes(&r, 0, &finishes)
	testing.expect(t, r.s.sess.sm.state == .Prompt && r.s.sess.sm.source == .Pgrp && r.s.state_settle_due_ns == 0)
	testing.expect_value(t, len(finishes), 1)
	if len(finishes) == 1 {
		testing.expect(t, finishes[0].status == .Ok && !finishes[0].has_code)
	}
}

@(test)
test_S_I9_wire_child_idle_report_reaches_row_and_shell_clears_it :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	r.s.sess.info.pid = 100
	core.core_session_proc_info(r.c, r.s, {pgid = 200, name = "opencode"})
	testing.expect_value(t, r.s.sess.sm.state, proto.Session_State.Running)
	finishes := make([dynamic]proto.Finish_Event, context.temp_allocator)
	_drain_finishes(&r, 0, &finishes)
	clear(&finishes)

	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]7501;state=idle:app=opencode:kind=turn:msg=cmVhZHk=\x07"))
	_drain_finishes(&r, 0, &finishes)
	testing.expect_value(t, r.s.sess.sm.state, proto.Session_State.Idle)
	testing.expect_value(t, len(finishes), 1)
	if len(finishes) == 1 {
		testing.expect(t, finishes[0].status == .Ok && !finishes[0].has_code)
	}
	title_buf: [64]u8
	row := core.core_row_get(r.c, r.s, title_buf[:])
	testing.expect_value(t, row.state, proto.Session_State.Idle)
	testing.expect_value(t, row.app, "opencode")
	testing.expect_value(t, row.kind, "turn")
	testing.expect_value(t, row.status, "ready")

	// Foreground back at the shell: the agent's report no longer applies.
	clear(&finishes)
	core.core_session_proc_info(r.c, r.s, {pgid = 100, name = "bash"})
	_drain_finishes(&r, 0, &finishes)
	row = core.core_row_get(r.c, r.s, title_buf[:])
	testing.expect_value(t, row.state, proto.Session_State.Prompt)
	testing.expect_value(t, row.app, "")
	testing.expect_value(t, row.kind, "")
	testing.expect_value(t, row.status, "")
	testing.expect_value(t, r.s.sess.program_status.state, extension.Program_State.Clear)
	testing.expect_value(t, len(finishes), 0) // the turn already finished when the child reported Idle
}

@(test)
test_S_I9_wire_report_before_child_pgrp_is_discarded :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	r.s.sess.info.pid = 100
	core.core_session_proc_info(r.c, r.s, {pgid = 100, name = "bash"})
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]7501;state=idle:app=fake\x07"))
	testing.expect_value(t, r.s.sess.sm.state, proto.Session_State.Prompt)
	testing.expect(t, !r.s.sess.sm.report_from_child)

	// The shell was foreground when the report arrived: it cannot vouch for it.
	core.core_session_proc_info(r.c, r.s, {pgid = 200, name = "opencode"})
	testing.expect_value(t, r.s.sess.sm.state, proto.Session_State.Running)
	title_buf: [64]u8
	row := core.core_row_get(r.c, r.s, title_buf[:])
	testing.expect_value(t, row.app, "")
	testing.expect_value(t, row.state, proto.Session_State.Running)
}

@(test)
test_S_I9_child_report_trusted_shell_report_discarded :: proc(t: ^testing.T) {
	// A report from the foreground program is trusted even if pgrp arrives later.
	sm := hl.sm_init()
	_ = hl.sm_apply_pgrp(&sm, .Child)
	idle, ok := extension.osc_7501_parse("state=idle:app=opencode:kind=turn")
	testing.expect(t, ok, "parse agent report")
	step := hl.sm_apply_osc7501(&sm, idle)
	testing.expect(t, step.state == .Idle && sm.report_from_child, "child's own idle is trusted")
	testing.expect_value(t, extension.program_status_app(&sm.report), "opencode")
	testing.expect_value(t, extension.program_status_kind(&sm.report), "turn")

	// Back to the shell, the report belongs to no foreground program and is gone.
	back := hl.sm_apply_pgrp(&sm, .Shell)
	testing.expect(t, back.state == .Prompt && !sm.report_from_child && sm.report.state == .Clear)

	// A report seen while the shell owns pgrp is spoofable: not trusted, dropped
	// when the child actually takes foreground.
	_ = hl.sm_apply_osc7501(&sm, idle)
	testing.expect(t, sm.state == .Prompt && !sm.report_from_child)
	_ = hl.sm_apply_pgrp(&sm, .Child)
	testing.expect(t, sm.state == .Running && !sm.report_from_child && sm.report.state == .Clear)
}
