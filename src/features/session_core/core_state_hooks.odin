package feature_session_core

// What the session state machine (FM-2, driven by hl.Engine) means for the
// core's clients: a command block starts or finishes, MSG_FINISH goes to
// every client that may see the session.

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
