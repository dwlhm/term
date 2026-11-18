package feature_session_core

// How requests end: the worker answers, the deadline passes, someone cancels,
// or a side goes away (its session, the sender's wait, a holding worker). A
// request that ends cancels the requests its work sent (children, by parent
// id), so a chain unwinds from wherever it was cut; its result goes to whoever
// waits for it, and the sender taking it frees it.

import proto "../session_proto"
import ipc "../../platform/ipc"

// core_request_finish ends r with status and text.
core_request_finish :: proc(c: ^Core, r: ^Core_Request, status: proto.Tell_Status, text: string) {
	if r.phase != .Running do return
	r.phase, r.status, r.finished_ns = .Finished, status, _now()
	r.text_len = _clean(r.text[:_copy_capped(r.text[:], text)])
	if r.worker_live && status != .Done && status != .Failed {
		b: [16]u8
		w := ipc.wire_writer(b[:])
		proto.enc_request_ended(&w, {sid = r.to, id = r.id, status = status})
		ipc.notify(&c.srv, r.worker, proto.MSG_REQUEST_ENDED, ipc.wire_bytes_written(&w))
	}
	core_request_row(c, r.to)
	core_request_row(c, r.from)
	for &child in c.requests.reqs {
		if child.phase == .Running && child.parent == r.id do core_request_finish(c, &child, .Cancelled, "the request it served ended")
	}
	_publish(c, r)
}

// core_requests_session_gone: session sid ended (exited or removed). What it
// runs ends with an error, what it sent is cancelled, its workers' NEXT fail.
core_requests_session_gone :: proc(c: ^Core, sid: u32) {
	for &r in c.requests.reqs {
		if r.phase != .Running do continue
		if r.to == sid do core_request_finish(c, &r, .Error, "the session ended")
		else if r.from == sid do core_request_finish(c, &r, .Cancelled, "the sender's session ended")
	}
	for &w in c.requests.workers {
		if !w.used || w.sid != sid do continue
		core_viewer_fail(c, &w.req, .Exited, "the session ended")
		w = {}
	}
}

// core_requests_viewer_gone: a connection closed. Its NEXT and RESULT waits
// go; a request it waited on is cancelled (its sender gave up) and one it
// took and held ends with an error.
core_requests_viewer_gone :: proc(c: ^Core, peer: ipc.Peer) {
	q := &c.requests
	for &w in q.workers {
		if !w.used || w.req.peer != peer do continue
		sid := w.sid
		w = {}
		core_request_row(c, sid)
	}
	for &w in q.waits do if w.used && w.req.peer == peer do w = {}
	for &r in q.reqs {
		if r.phase != .Running do continue
		if r.waiting && r.waiter.peer == peer {
			r.waiting = false
			core_request_finish(c, &r, .Cancelled, "the sender stopped waiting")
			r = {} // nobody is left to read it
		} else if r.worker_live && r.worker == peer {
			r.worker_live = false
			if r.hold do core_request_finish(c, &r, .Error, "the worker went away")
		}
	}
}

// core_requests_due ends what timed out and forgets results nobody read.
core_requests_due :: proc(c: ^Core, now: i64) {
	q := &c.requests
	for &r in q.reqs {
		switch {
		case r.phase == .Running && now >= r.due_ns:
			core_request_finish(c, &r, .Timeout, "timed out")
		case r.phase == .Finished && now >= r.finished_ns + CORE_RESULT_TTL_MS * 1_000_000:
			r = {}
		}
	}
	for &w in q.workers {
		if !w.used || w.due_ns == 0 || now < w.due_ns do continue
		sid := w.sid
		core_viewer_fail(c, &w.req, .Timeout, "no request came in time")
		w = {}
		core_request_row(c, sid)
	}
	for &w in q.waits {
		if !w.used || w.due_ns == 0 || now < w.due_ns do continue
		core_viewer_fail(c, &w.req, .Timeout, "no request ended in time")
		w = {}
	}
}

// core_requests_next_ns: the nearest deadline (-1 = none).
core_requests_next_ns :: proc(c: ^Core) -> (due: i64) {
	due = -1
	for &r in c.requests.reqs {
		if r.phase == .Running do due = _earliest_due(due, r.due_ns)
		if r.phase == .Finished do due = _earliest_due(due, r.finished_ns + CORE_RESULT_TTL_MS * 1_000_000)
	}
	for &w in c.requests.workers do if w.used && w.due_ns > 0 do due = _earliest_due(due, w.due_ns)
	for &w in c.requests.waits do if w.used && w.due_ns > 0 do due = _earliest_due(due, w.due_ns)
	return
}

// _publish hands finished r to whoever waits for it; the sender taking it
// (its waiting TELL, or its own RESULT wait) frees it.
@(private = "file")
_publish :: proc(c: ^Core, r: ^Core_Request) {
	taken := false
	if r.waiting {
		_send_result(c, &r.waiter, r, .Finished)
		r.waiting, taken = false, true
	}
	for &w in c.requests.waits {
		if !w.used || !_wait_names(&w, r.id) do continue
		_send_result(c, &w.req, r, .Finished)
		taken ||= principal_text(&w.owner) == principal_text(&r.owner)
		w = {}
	}
	if taken do r^ = {}
}

@(private = "file")
_earliest_due :: proc(a, b: i64) -> i64 { return b if a < 0 || b < a else a }
