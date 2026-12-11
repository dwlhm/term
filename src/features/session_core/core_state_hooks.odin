package feature_session_core

// What the session state machine (FM-2, driven by hl.Engine) means for the
// core's clients: a command block starts or finishes, MSG_FINISH goes to
// every client that may see the session, and the session a creator named
// as its notify target gets a one-line report.

import "core:fmt"
import proto "../../../packages/session_wire"
import hl "../../../packages/headless"
import codec "../../../packages/ipc/codec"

// core_link_on_osc133: a shell mark opens or fills a command block (the state
// machine itself hears it through the engine).
core_link_on_osc133 :: proc(user: rawptr, payload: string) {
	l := (^Core_Link)(user)
	s := core_session_find(l.core, l.id)
	if s == nil do return
	mark, _, _ := hl.parse_osc133_payload(payload)
	#partial switch mark {
	case .B: core_block_on_osc133_b(s)
	case .C: core_block_on_osc133_c(l.core, s)
	}
}

// core_state_finish: a command or a program's turn ended.
core_state_finish :: proc(c: ^Core, f: hl.Finish) {
	s := core_session_find(c, f.session)
	if s == nil do return
	core_block_finish(c, s, f.step)
	buf: [16]u8
	w := codec.wire_writer(buf[:])
	proto.enc_finish_event(&w, {id = s.id, seq = f.seq, has_code = f.step.has_code, exit_code = f.step.finish_code, status = f.step.finish_status})
	core_notify_session(c, s, proto.MSG_FINISH, codec.wire_bytes_written(&w))
}

// core_notify_report types one safety-net line into the notify target's PTY
// through the same input path as `termctl send`. A stale target is dropped.
// state is .Blocked, .Idle (the agent finished a turn) or .Exit.
core_notify_report :: proc(c: ^Core, r: hl.State_Report) {
	s := core_session_find(c, r.session)
	if s == nil || s.notify == 0 || s.notify == s.id do return
	t := core_session_find(c, s.notify)
	if t == nil || hl.session_exited(t.sess) do return
	name_buf: [64]u8
	name := _notify_safe_name(core_session_name(s), name_buf[:])
	buf: [256]u8
	n := 0
	#partial switch r.state {
	case .Blocked:
		n = len(fmt.bprintf(buf[:], "[term] session %d %s is blocked\r", s.id, name))
	case .Idle:
		n = len(fmt.bprintf(buf[:], "[term] session %d %s is idle\r", s.id, name))
	case .Exit:
		n = len(fmt.bprintf(buf[:], "[term] session %d %s exited %d\r", s.id, name, i32(hl.session_exit_code(s.sess))))
	}
	if n > 0 do core_send_input(c, t, buf[:n])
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
