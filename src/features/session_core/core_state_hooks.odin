package feature_session_core

// What the session state machine (FM-2, driven by hl.Engine) means for the
// core's clients: MSG_FINISH goes to every client that may see the session.

import proto "../../../packages/session_wire"
import hl "../../../packages/headless"
import codec "../../../packages/ipc/codec"

// core_state_finish: a command or a program's turn ended.
core_state_finish :: proc(c: ^Core, f: hl.Finish) {
	s := core_session_find(c, f.session)
	if s == nil do return
	buf: [16]u8
	w := codec.wire_writer(buf[:])
	proto.enc_finish_event(&w, {id = s.id, seq = f.seq, has_code = f.step.has_code, exit_code = f.step.finish_code, status = f.step.finish_status})
	core_notify_session(c, s, proto.MSG_FINISH, codec.wire_bytes_written(&w))
}
