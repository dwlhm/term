package feature_session_core

// MSG_SNAPSHOT: the parsed screen of a session for automation (hl.snapshot):
// rows as style runs, cursor, modes, shell (OSC 133) and program (OSC 7501)
// state. No side effects: it never resizes, scrolls or focuses the session.

import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"
import proto "../../../packages/session_wire"
import hl "../../../packages/headless"

core_viewer_snapshot :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Snapshot_Request
	if !ipc.request_decode(req, &m, proto.dec_snapshot_req) do return
	s := _target(c, req, m.id, false)
	if s == nil do return
	if s.stitch != nil && s.stitch.active {
		core_viewer_fail(c, req, .Busy, "a read is scrolling this session")
		return
	}
	defer free_all(context.temp_allocator)
	// A screen that does not fit with its history is sent with less of it.
	history := min(int(m.history), proto.SNAPSHOT_HISTORY_MAX)
	for {
		w := codec.wire_writer(c.msg)
		proto.enc_snapshot(&w, hl.snapshot(s.sess, m.since, history, context.temp_allocator))
		if w.ok {
			ipc.reply(&c.srv, req^, codec.wire_bytes_written(&w))
			return
		}
		if history == 0 {
			core_viewer_fail(c, req, .Bad_Request, "the screen does not fit in one snapshot")
			return
		}
		history /= 2
	}
}
