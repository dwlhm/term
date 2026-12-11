package feature_session_core

// MSG_SETTLE and MSG_WATCH (packages/headless/wait.odin keeps the waits):
// the core opens them, steps them at the times law H4 asks for (core_waits_due
// each round, core_waits_before_input ahead of a session's output or exit),
// and answers each one's request.

import "core:time"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"
import hl "../../../packages/headless"

// Core_Wait_Req: the request an open wait answers.
Core_Wait_Req :: struct {
	ticket: hl.Ticket, // hl.NO_TICKET = a free slot
	req:    ipc.Request,
}

core_viewer_settle :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Settle_Request
	if !ipc.request_decode(req, &m, proto.dec_settle_req) do return
	s := _target(c, req, m.id, false)
	if s == nil do return
	now := c.clock.mono_ns
	cond := hl.Settle_Cond{since = m.since, quiet_ns = _ms_ns(m.quiet_ms)}
	t, err := hl.wait_settle(&c.waits, s.sess, core_client_of(c, req.peer), cond, _ms_ns(m.timeout_ms), now, core_reading(s), &c.wait_out)
	_wait_opened(c, req, t, err, "too many settle waits")
}

// core_viewer_watch answers on the next shell-integration edge (OSC 133) or
// exit: at once when it already happened (exit, or a command finished after
// since).
core_viewer_watch :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Watch_Request
	if !ipc.request_decode(req, &m, proto.dec_watch_req) do return
	s := _target(c, req, m.id, false)
	if s == nil do return
	t, err := hl.wait_watch(&c.waits, s.sess, core_client_of(c, req.peer), {events = m.events}, m.has_since, m.since, _ms_ns(m.timeout_ms), c.clock.mono_ns, &c.wait_out)
	_wait_opened(c, req, t, err, "too many active watchers")
}

// core_reading: a read scrolls s, so its screen is not the program's.
core_reading :: proc(s: ^Core_Session) -> bool {
	return s.stitch != nil && s.stitch.active
}

// core_waits_due judges every session's waits at the round's time.
core_waits_due :: proc(c: ^Core, now: i64) {
	for &s in c.sessions do if s.used do hl.waits_due(&c.waits, s.sess, now, core_reading(&s), &c.wait_out)
	core_waits_answer(c)
}

// core_waits_before_input judges s's waits that are due before output or an
// exit of the same instant changes it (law H4).
core_waits_before_input :: proc(c: ^Core, s: ^Core_Session) {
	hl.waits_due(&c.waits, s.sess, c.clock.mono_ns, core_reading(s), &c.wait_out)
	core_waits_answer(c)
}

// core_waits_cancel_viewer drops a disconnected viewer's waits.
core_waits_cancel_viewer :: proc(c: ^Core, peer: ipc.Peer, client: hl.Client_Id) {
	hl.waits_client_gone(&c.waits, client)
	for &r in c.wait_reqs do if r.ticket != hl.NO_TICKET && r.req.peer == peer do r = {}
}

// core_waits_answer sends every answer the waits produced: a result only
// while the client may still observe the session (core_wait_allowed).
core_waits_answer :: proc(c: ^Core) {
	defer clear(&c.wait_out)
	for a in c.wait_out {
		r := _wait_req(c, a.ticket)
		if r == nil do continue
		req := r.req
		r^ = {}
		switch res in a.result {
		case hl.Wait_Fail:
			core_viewer_fail(c, &req, res.code, res.reason)
		case proto.Settle_Result:
			if s := core_session_find(c, a.session); s != nil && core_wait_allowed(c, &req, .Observe, s) {
				w := codec.wire_writer(c.msg)
				proto.enc_settle_result(&w, res)
				ipc.reply(&c.srv, req, codec.wire_bytes_written(&w))
			}
		case proto.Watch_Result:
			if s := core_session_find(c, a.session); s != nil && core_wait_allowed(c, &req, .Observe, s) {
				w := codec.wire_writer(c.msg)
				proto.enc_watch_result(&w, res)
				ipc.reply(&c.srv, req, codec.wire_bytes_written(&w))
			}
		}
	}
}

// _wait_opened keeps req for the wait hl opened (answering it when the wait
// was answered at once), or answers why none was (full: when that kind of
// wait is at its limit).
@(private = "file")
_wait_opened :: proc(c: ^Core, req: ^ipc.Request, t: hl.Ticket, err: hl.Wait_Error, full: string) {
	switch err {
	case .None:
		for &r in c.wait_reqs {
			if r.ticket != hl.NO_TICKET do continue
			r = {ticket = t, req = req^}
			break
		}
		core_waits_answer(c)
	case .No_Event:
		core_viewer_fail(c, req, .Bad_Request, "a watch needs an event")
	case .Full:
		core_viewer_fail(c, req, .Busy, full)
	}
}

@(private = "file")
_wait_req :: proc(c: ^Core, t: hl.Ticket) -> ^Core_Wait_Req {
	for &r in c.wait_reqs do if r.ticket == t do return &r
	return nil
}

@(private = "file")
_ms_ns :: proc(ms: u32) -> i64 { return i64(ms) * i64(time.Millisecond) }
