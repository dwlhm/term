package feature_session_core

// Requests from clients (core_request.odin): TELL, CANCEL, NEXT, UNLISTEN,
// ANSWER, PROGRESS and RESULT. TELL, NEXT, UNLISTEN, ANSWER and PROGRESS passed the grant check
// for input to their session (core_grant.odin); CANCEL and RESULT name a
// request, so they are checked here against its sender.

import proto "../session_proto"
import ss "../../../packages/state_sync"
import ipc "../../platform/ipc"

core_viewer_tell :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Tell_Request
	if !ipc.request_decode(req, &m, proto.dec_tell_req) do return
	v := core_viewer_of(c, req.peer)
	if v == nil do return
	if s := core_session_find(c, m.to); s == nil || s.exited {
		core_viewer_fail(c, req, .Not_Found if s == nil else .Exited, "no such session" if s == nil else "the session has exited")
		return
	}
	from := m.from
	if from != 0 && core_session_find(c, from) == nil do from = 0 // a stale $TERM_SESSION_ID
	if from != 0 && !core_viewer_may_read(v, from) {
		core_viewer_fail(c, req, .Forbidden, "this client may not speak for that session")
		return
	}
	res := core_request_tell(c, req, m, from, v.principal)
	waits := m.wait && res.phase == .Accepted
	_answer_result(c, req, res, final = !waits) // a waiting TELL hears Accepted as progress
}

core_viewer_cancel :: proc(c: ^Core, req: ^ipc.Request) {
	id: u64
	if !ipc.request_decode(req, &id, proto.dec_request_id) do return
	r := core_request_find(c, id)
	if r == nil || r.phase != .Running {
		core_viewer_fail(c, req, .Not_Found, "no such running request")
		return
	}
	if !_is_sender(c, req, r) && !_may_input(c, req, r.to) {
		core_viewer_fail(c, req, .Forbidden, "only its sender or a client that may give its session input cancels a request")
		return
	}
	core_request_finish(c, r, .Cancelled, "cancelled")
	_ok(c, req)
}

core_viewer_next :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Next_Request
	if !ipc.request_decode(req, &m, proto.dec_next_req) do return
	if s := core_session_find(c, m.sid); s == nil || s.exited {
		core_viewer_fail(c, req, .Not_Found if s == nil else .Exited, "no such session" if s == nil else "the session has exited")
		return
	}
	if !core_request_next(c, req, m) do core_viewer_fail(c, req, .Busy, "too many workers wait")
}

// core_viewer_unlisten withdraws one NEXT of the asking connection.
core_viewer_unlisten :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Unlisten_Request
	if !ipc.request_decode(req, &m, proto.dec_unlisten) do return
	if !core_request_unlisten(c, req.peer, m) {
		core_viewer_fail(c, req, .Not_Found, "no such NEXT waits")
		return
	}
	_ok(c, req)
}

// core_viewer_answer handles MSG_ANSWER (final) and MSG_PROGRESS.
core_viewer_answer :: proc(c: ^Core, req: ^ipc.Request, final: bool) {
	m: proto.Answer_Msg
	if !ipc.request_decode(req, &m, proto.dec_answer) do return
	r, code, why := core_request_running(c, m.sid, m.id)
	if r == nil {
		core_viewer_fail(c, req, code, why)
		return
	}
	if final do core_request_finish(c, r, .Failed if m.failed else .Done, m.text)
	else do core_request_progress(c, r, m.text)
	_ok(c, req)
}

// core_viewer_result reads a request now, or waits until one of several ends.
core_viewer_result :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Result_Request
	if !ipc.request_decode(req, &m, proto.dec_result_req) do return
	ids := m.ids[:m.n_ids]
	for id in ids {
		r := core_request_find(c, id)
		if r == nil {
			core_viewer_fail(c, req, .Not_Found, "no such request (unknown, read already or expired)")
			return
		}
		if !_is_sender(c, req, r) {
			core_viewer_fail(c, req, .Forbidden, "only its sender reads a request's result")
			return
		}
	}
	for id in ids[:1 if !m.wait else len(ids)] {
		r := core_request_find(c, id)
		if !m.wait || r.phase == .Finished {
			_answer_result(c, req, _result_of(r, .Finished if r.phase == .Finished else .Running), final = true)
			if r.phase == .Finished do r^ = {} // its sender took it
			return
		}
	}
	for &w in c.requests.waits {
		if w.used do continue
		v := core_viewer_of(c, req.peer)
		w = {used = true, follow = m.follow, owner = v.principal, req = req^, due_ns = _now() + i64(m.timeout_ms) * 1_000_000 if m.timeout_ms > 0 else 0}
		w.n_ids = copy(w.ids[:], ids)
		return
	}
	core_viewer_fail(c, req, .Busy, "too many result waits")
}

// _reply_next answers a worker's NEXT with the request it took.
@(private)
_reply_next :: proc(c: ^Core, req: ipc.Request, r: ^Core_Request) {
	w := ipc.wire_writer(c.msg)
	proto.enc_next_result(&w, {id = r.id, from = r.from, parent = r.parent, body = string(r.body[:r.body_len])})
	ipc.reply(&c.srv, req, ipc.wire_bytes_written(&w))
}

// _send_result tells the waiter req about r: Finished ends its request,
// Progress keeps it waiting.
@(private)
_send_result :: proc(c: ^Core, req: ^ipc.Request, r: ^Core_Request, phase: proto.Tell_Phase) {
	_answer_result(c, req, _result_of(r, phase), final = phase == .Finished)
}

@(private = "file")
_result_of :: proc(r: ^Core_Request, phase: proto.Tell_Phase) -> proto.Tell_Result {
	return {
		id = r.id, phase = phase, status = r.status, from = r.from, to = r.to,
		progress = string(r.progress[:r.progress_len]),
		text = string(r.text[:r.text_len]) if phase == .Finished else "",
	}
}

@(private = "file")
_answer_result :: proc(c: ^Core, req: ^ipc.Request, res: proto.Tell_Result, final: bool) {
	w := ipc.wire_writer(c.msg)
	proto.enc_tell_result(&w, res)
	if final do ipc.reply(&c.srv, req^, ipc.wire_bytes_written(&w))
	else do ipc.progress(&c.srv, req^, ipc.wire_bytes_written(&w))
}

@(private = "file")
_is_sender :: proc(c: ^Core, req: ^ipc.Request, r: ^Core_Request) -> bool {
	v := core_viewer_of(c, req.peer)
	return v != nil && principal_text(&v.principal) == principal_text(&r.owner)
}

@(private = "file")
_may_input :: proc(c: ^Core, req: ^ipc.Request, sid: u32) -> bool {
	v := core_viewer_of(c, req.peer)
	if v == nil do return false
	ok, _ := ss.grant_allows(v.grant, .Input, sid, false, _now_unix())
	return ok
}
