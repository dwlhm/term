package feature_session_core

// Requests (msg_request.odin): one party asks a session to process something
// and gets exactly one result back. A worker of the session waits in NEXT and
// takes it; there is no queue, so with no worker waiting a TELL is rejected at
// once. A request runs until its worker answers, it times out, someone
// cancels it or a side goes away (core_request_end.odin); its result is kept
// for its sender (by principal) until read or CORE_RESULT_TTL_MS.

import proto "../session_proto"
import ipc "../../platform/ipc"

CORE_MAX_REQUESTS       :: 32
CORE_MAX_WORKERS        :: 64 // NEXT waits
CORE_MAX_RESULT_WAITS   :: 64
CORE_REQUEST_TIMEOUT_MS :: 30 * 60 * 1000
CORE_RESULT_TTL_MS      :: 10 * 60 * 1000

Request_Phase :: enum u8 { Free, Running, Finished }

Request_Counts :: struct { listening, serving: u32 }

Core_Request :: struct {
	phase:        Request_Phase,
	id, parent:   u64,
	from, to:     u32,
	owner:        Principal, // the sender's: it reads and cancels the result
	status:       proto.Tell_Status,
	waiting:      bool, // the sender's TELL waits: waiter gets progress and the result
	waiter:       ipc.Request,
	worker:       ipc.Peer, // the connection that took it
	worker_live:  bool,     // still connected: it hears MSG_REQUEST_ENDED
	hold:         bool,     // it ends when the worker's connection goes
	due_ns:       i64,
	finished_ns:  i64,
	body_len:     int,
	text_len:     int,
	progress_len: int,
	body:         [proto.TELL_BODY_MAX]u8,
	text:         [proto.TELL_TEXT_MAX]u8,
	progress:     [proto.TELL_PROGRESS_MAX]u8,
}

// Core_Worker: a NEXT waiting for a request to sid.
Core_Worker :: struct {
	used:   bool,
	sid:    u32,
	hold:   bool,
	req:    ipc.Request,
	due_ns: i64, // 0 = no deadline
}

// Core_Result_Wait: a RESULT waiting until one of ids ends.
Core_Result_Wait :: struct {
	used:   bool,
	follow: bool, // progress too
	owner:  Principal,
	req:    ipc.Request,
	ids:    [proto.RESULT_MAX_IDS]u64,
	n_ids:  int,
	due_ns: i64,
}

Core_Requests :: struct {
	next_id: u64,
	reqs:    []Core_Request, // allocated with the core (CORE_MAX_REQUESTS)
	workers: [CORE_MAX_WORKERS]Core_Worker,
	waits:   [CORE_MAX_RESULT_WAITS]Core_Result_Wait,
}

core_requests_init :: proc(q: ^Core_Requests) {
	q.next_id = 1
	q.reqs = make([]Core_Request, CORE_MAX_REQUESTS)
}

core_requests_destroy :: proc(q: ^Core_Requests) {
	delete(q.reqs)
	q.reqs = nil
}

// core_request_tell starts a request to a worker of to, or says why not;
// res is what the sender hears first.
core_request_tell :: proc(c: ^Core, req: ^ipc.Request, m: proto.Tell_Request, from: u32, owner: Principal) -> (res: proto.Tell_Result) {
	q := &c.requests
	res = {phase = .Rejected, from = from, to = m.to}
	wi := -1
	for &w, i in q.workers do if w.used && w.sid == m.to { wi = i; break }
	switch {
	case !_has_visible(m.body):              res.reject = .Empty
	case len(m.body) > proto.TELL_BODY_MAX: res.reject = .Too_Large
	case wi < 0:                             res.reject = .Busy if core_requests_counts(c, m.to).serving > 0 else .Not_Listening
	}
	if res.reject != .None do return
	ri := _request_alloc(q)
	if ri < 0 {
		res.reject = .Full
		return
	}
	r := &q.reqs[ri]
	r.phase, r.id, r.from, r.to, r.owner = .Running, q.next_id, from, m.to, owner
	q.next_id += 1
	r.parent = _parent_of(q, from, m.parent)
	r.due_ns = _now() + i64(m.timeout_ms if m.timeout_ms > 0 else CORE_REQUEST_TIMEOUT_MS) * 1_000_000
	r.body_len = _clean(r.body[:copy(r.body[:], m.body)])
	if m.wait do r.waiting, r.waiter = true, req^
	w := &q.workers[wi]
	r.worker, r.worker_live, r.hold = w.req.peer, true, w.hold
	_reply_next(c, w.req, r)
	w^ = {}
	core_request_row(c, r.to)
	core_request_row(c, r.from)
	return {id = r.id, phase = .Accepted, from = from, to = m.to}
}

// core_request_next adds a worker of sid waiting for one request; false: too
// many wait.
core_request_next :: proc(c: ^Core, req: ^ipc.Request, m: proto.Next_Request) -> bool {
	for &w in c.requests.workers {
		if w.used do continue
		w = {used = true, sid = m.sid, hold = m.hold, req = req^, due_ns = _now() + i64(m.timeout_ms) * 1_000_000 if m.timeout_ms > 0 else 0}
		core_request_row(c, m.sid)
		return true
	}
	return false
}

// core_request_unlisten: the NEXT peer sent as m.req on m.sid stops waiting
// (it fails Not_Found); false: no such NEXT waits.
core_request_unlisten :: proc(c: ^Core, peer: ipc.Peer, m: proto.Unlisten_Request) -> bool {
	for &w in c.requests.workers {
		if !w.used || w.sid != m.sid || w.req.peer != peer || ipc.request_ticket(w.req) != ipc.Ticket(m.req) do continue
		core_viewer_fail(c, &w.req, .Not_Found, "the worker stopped listening")
		w = {}
		core_request_row(c, m.sid)
		return true
	}
	return false
}

// core_request_running finds request id of session sid that still runs, or
// says why it cannot be answered.
core_request_running :: proc(c: ^Core, sid: u32, id: u64) -> (^Core_Request, proto.Fail_Code, string) {
	r := core_request_find(c, id)
	switch {
	case r == nil:          return nil, .Not_Found, "no such request (it ended and was read, or expired)"
	case r.to != sid:       return nil, .Bad_Request, "that request went to another session"
	case r.phase != .Running: return nil, .Exited, "the request already ended"
	}
	return r, {}, ""
}

// core_request_progress replaces r's progress note; whoever follows it hears.
core_request_progress :: proc(c: ^Core, r: ^Core_Request, text: string) {
	r.progress_len = _clean(r.progress[:_copy_capped(r.progress[:], text)])
	if r.waiting do _send_result(c, &r.waiter, r, .Progress)
	for &w in c.requests.waits do if w.used && w.follow && _wait_names(&w, r.id) do _send_result(c, &w.req, r, .Progress)
}

core_request_find :: proc(c: ^Core, id: u64) -> ^Core_Request {
	if id == 0 do return nil
	for &r in c.requests.reqs do if r.phase != .Free && r.id == id do return &r
	return nil
}

// core_requests_counts: sid's part in requests, for its session row.
core_requests_counts :: proc(c: ^Core, sid: u32) -> (n: Request_Counts) {
	for &w in c.requests.workers do if w.used && w.sid == sid do n.listening += 1
	for &r in c.requests.reqs do if r.phase == .Running && r.to == sid do n.serving += 1
	return
}

// core_request_row: sid's row changed (no row for 0, outside term).
core_request_row :: proc(c: ^Core, sid: u32) {
	if s := core_session_find(c, sid); s != nil do core_row_changed(c, s)
}

// _parent_of: the request of from that a new one serves: the named one when
// from runs it, else the only one from runs (0 = none or ambiguous).
@(private = "file")
_parent_of :: proc(q: ^Core_Requests, from: u32, named: u64) -> u64 {
	if from == 0 do return 0
	only: u64
	n := 0
	for &r in q.reqs {
		if r.to != from || r.phase != .Running do continue
		if r.id == named do return named
		only = r.id
		n += 1
	}
	return only if n == 1 && named == 0 else 0
}

@(private = "file")
_request_alloc :: proc(q: ^Core_Requests) -> int {
	for &r, i in q.reqs {
		if r.phase != .Free do continue
		r = {}
		return i
	}
	return -1
}

@(private)
_wait_names :: proc(w: ^Core_Result_Wait, id: u64) -> bool {
	for x in w.ids[:w.n_ids] do if x == id do return true
	return false
}
