package feature_session_core

// Core wiring for Session_SM: OSC 133 / OSC 7501 hooks, pgrp classification,
// zero-allocation MSG_FINISH notices, and SettleToPrompt deadline handling.

import "core:fmt"
import parser "../../../packages/vt/parser"
import extension "../../../packages/vt/extension"
import ipc "../../../packages/ipc"
import session "../session"
import proto "../../../packages/session_wire"
CORE_STATE_SETTLE_MS :: 1500 // quiet time with pgrp=shell before SettleToPrompt (S-L1)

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

classify_pgrp :: proc(session_pid, fg_pgid: i32, fg_name: string) -> Pgrp_Kind {
	if fg_pgid > 0 && session_pid > 0 && fg_pgid != session_pid do return .Child
	if len(fg_name) > 0 && fg_name != "login" && !session.session_is_shell_process(fg_name) do return .Child
	return .Shell
}

core_state_emit_finish :: proc(c: ^Core, s: ^Core_Session, step: State_Step) {
	if s.replaying || step.finish_delta != 1 do return
	core_block_finish(c, s, step)
	buf: [16]u8
	w := ipc.wire_writer(buf[:])
	proto.enc_finish_event(&w, {id = s.id, seq = s.sm.finish_seq, has_code = step.has_code, exit_code = step.finish_code, status = step.finish_status})
	core_notify_session(c, s, proto.MSG_FINISH, ipc.wire_bytes_written(&w))
}

// core_notify_report types one safety-net line into the parent's PTY through
// the same input path as `termctl send`. A replay or a stale target is dropped.
// state is .Blocked, .Idle (the agent finished a turn) or .Exit.
core_notify_report :: proc(c: ^Core, s: ^Core_Session, state: proto.Session_State) {
	if s.replaying || s.notify == 0 || s.notify == s.id do return
	t := core_session_find(c, s.notify)
	if t == nil || t.exited do return
	name_buf: [64]u8
	name := _notify_safe_name(core_session_name(s), name_buf[:])
	buf: [256]u8
	n := 0
	#partial switch state {
	case .Blocked:
		n = len(fmt.bprintf(buf[:], "[term] session %d %s is blocked\r", s.id, name))
	case .Idle:
		n = len(fmt.bprintf(buf[:], "[term] session %d %s is idle\r", s.id, name))
	case .Exit:
		n = len(fmt.bprintf(buf[:], "[term] session %d %s exited %d\r", s.id, name, s.exit.code))
	}
	if n > 0 do core_send_input(c, t, buf[:n])
}

core_state_schedule_settle :: proc(s: ^Core_Session, now: i64) {
	if s.sm.alive && s.sm.pgrp == .Shell && s.sm.state != .Prompt {
		s.state_settle_due_ns = now + CORE_STATE_SETTLE_MS * 1_000_000
	} else {
		s.state_settle_due_ns = 0
	}
}

core_state_on_osc133 :: proc(user: rawptr, payload: string) {
	l := (^Core_Link)(user)
	s := core_session_find(l.core, l.id)
	if s == nil do return
	mark, has_code, code := parse_osc133_payload(payload)
	#partial switch mark {
	case .B:
		core_block_on_osc133_b(s)
	case .C:
		core_block_on_osc133_c(l.core, s)
	}
	step := sm_apply_osc133(&s.sm, mark, has_code, code)
	core_state_emit_finish(l.core, s, step)
}

core_state_on_osc7501 :: proc(user: rawptr, status: extension.Program_Status) {
	l := (^Core_Link)(user)
	s := core_session_find(l.core, l.id)
	if s == nil do return
	prev_source := s.sm.source
	step := sm_apply_osc7501(&s.sm, status)
	core_state_emit_finish(l.core, s, step)
	if n := sm_notify_state(prev_source, step); n != .Prompt do core_notify_report(l.core, s, n)
}

core_state_on_proc_info :: proc(c: ^Core, s: ^Core_Session, info: proto.Proc_Info_Msg) {
	pg := classify_pgrp(s.sess.info.pid, info.pgid, info.name)
	had_report := s.sm.report_from_child
	step := sm_apply_pgrp(&s.sm, pg)
	if had_report && s.sm.pgrp == .Shell do s.sess.program_status = {}
	core_row_changed(c, s)
	if step.prev_state != .Running && step.state == .Running && !s.block.active {
		core_block_start(c, s, .Pgrp)
	}
	core_state_emit_finish(c, s, step)
	if s.sm.alive && s.sm.pgrp == .Shell && s.sm.state != .Prompt {
		if s.state_settle_due_ns == 0 do core_state_schedule_settle(s, _now())
	} else {
		s.state_settle_due_ns = 0
	}
}

core_state_on_exit :: proc(c: ^Core, s: ^Core_Session) {
	step := sm_apply_exit(&s.sm)
	s.state_settle_due_ns = 0
	if s.block.active do core_block_finish(c, s, step)
	core_notify_report(c, s, .Exit)
}

core_state_settle_due :: proc(c: ^Core, now: i64) {
	for &s in c.sessions {
		if !s.used || s.state_settle_due_ns == 0 || now < s.state_settle_due_ns do continue
		s.state_settle_due_ns = 0
		step := sm_settle_to_prompt(&s.sm)
		core_state_emit_finish(c, &s, step)
		core_row_changed(c, &s)
	}
}

// _notify_safe_name keeps the line inert when the parent is a shell: the name
// is chosen by whoever created the child, so only [A-Za-z0-9._-] pass.
@(private = "file")
_notify_safe_name :: proc(name: string, out: []u8) -> string {
	n := 0
	for i in 0 ..< len(name) {
		if n == len(out) do break
		ch := name[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '.' || ch == '_' || ch == '-'
		out[n] = ch if ok else '_'
		n += 1
	}
	return string(out[:n])
}
