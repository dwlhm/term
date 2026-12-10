package feature_session_core

// Helper operations for core queue viewer handlers: validation, dispatch,
// periodic tick (lease reclamation, timeout expiration), and error mapping.

import proto "../session_proto"
import ipc "../../../packages/ipc"
import pi "../../platform/procinfo"

core_queue_dispatch_tell :: proc(s: ^Core_Session, m: proto.Queue_Tell_Request, from: u32, sender: Queue_Worker_Id, now: i64) -> (^Queue_Task, u32, Queue_Err) {
	switch m.action {
	case .Create:
		seq, err := qsm_tell_create(&s.queue, from, m.urgency, m.text, m.timeout_ms, now)
		if err != .None do return nil, 0, err
		t := qsm_find(&s.queue, seq)
		t.by = sender.principal
		return t, 1, .None
	case .Reply:     return qsm_reply(&s.queue, m.seq, from, sender, m.text, now)
	case .Done_Ok:   return qsm_done(&s.queue, m.seq, from, sender, .Ok, m.text, now)
	case .Done_Fail: return qsm_done(&s.queue, m.seq, from, sender, .Fail, m.text, now)
	case .Cancel:
		t, err := qsm_cancel(&s.queue, m.seq, now)
		return t, 0, err
	}
	return nil, 0, .Bad_Request
}

// core_viewer_speaks_for: v may act as session x (a TELL's from, a claim's
// worker): its process runs inside x's program (found by walking parent pids,
// like a guest's tree) or it has control of x. Sight of x is not enough.
core_viewer_speaks_for :: proc(v: ^Core_Viewer, x: ^Core_Session) -> bool {
	if core_viewer_allows(v, .Act, x) do return true
	prog := x.sess.info.pid
	if v.pid <= 0 || prog <= 0 || x.exited do return false
	chain: [CORE_GUEST_DEPTH]pi.Proc_Id
	for a in chain[:pi.proc_ancestors(v.pid, chain[:])] do if a.pid == prog do return true
	return false
}

// core_queue_may_cancel: v sent task seq (its principal) or controls s.
// An unknown seq is left to the queue to answer.
core_queue_may_cancel :: proc(v: ^Core_Viewer, s: ^Core_Session, seq: u32) -> bool {
	t := qsm_find(&s.queue, seq)
	if t == nil || principal_text(&t.by) == principal_text(&v.principal) do return true
	return core_viewer_allows(v, .Act, s)
}

core_queue_tick :: proc(c: ^Core, s: ^Core_Session, now: i64) {
	reclaimed := qsm_reclaim_expired(&s.queue, now)
	expired := qsm_expire_timeouts(&s.queue, now)
	if expired > 0 {
		for &t in s.queue.tasks do if t.state == .Timeout do core_queue_wake_waiters(c, &t)
	}
	if reclaimed > 0 || expired > 0 do core_queue_wake_claimers(c, s, now)
	if reclaimed > 0 || expired > 0 do core_row_changed(c, s)
}

core_queue_session :: proc(c: ^Core, req: ^ipc.Request, sid: u32, need_live: bool) -> ^Core_Session {
	s := core_session_find(c, sid)
	if s == nil {
		core_viewer_fail(c, req, .Not_Found, "no such session")
		return nil
	}
	if need_live && s.exited {
		core_viewer_fail(c, req, .Exited, "the session has exited")
		return nil
	}
	return s
}

core_queue_check_from :: proc(c: ^Core, req: ^ipc.Request, v: ^Core_Viewer, from: u32) -> (u32, bool) {
	if from == 0 do return 0, true
	fs := core_session_find(c, from)
	if fs == nil do return 0, true
	if !core_viewer_speaks_for(v, fs) {
		core_viewer_fail(c, req, .Forbidden, "this client may not speak for that session")
		return 0, false
	}
	return from, true
}

core_queue_check_worker :: proc(c: ^Core, req: ^ipc.Request, v: ^Core_Viewer, wsid: u32) -> (u32, bool) {
	if wsid == 0 do return 0, true
	ws := core_session_find(c, wsid)
	if ws == nil || ws.exited {
		core_viewer_fail(c, req, .Not_Found if ws == nil else .Exited, "worker session is not alive")
		return 0, false
	}
	if !core_viewer_speaks_for(v, ws) {
		core_viewer_fail(c, req, .Forbidden, "this client may not claim for that session")
		return 0, false
	}
	return wsid, true
}

core_queue_reply_tell :: proc(c: ^Core, req: ^ipc.Request, t: ^Queue_Task, msg_seq: u32) {
	b: [32]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_tell_res(&w, {session = t.session, seq = t.seq, msg_seq = msg_seq, state = t.state, urgency = t.urgency, done_result = t.done_result})
	ipc.reply(&c.srv, req^, ipc.wire_bytes_written(&w))
}

core_queue_fail_qerr :: proc(c: ^Core, req: ^ipc.Request, err: Queue_Err) {
	switch err {
	case .None:
	case .Empty:           core_viewer_fail(c, req, .Bad_Request, "empty message text")
	case .Too_Large:       core_viewer_fail(c, req, .Bad_Request, "message text exceeds limit")
	case .Cap_Full:        core_viewer_fail(c, req, .Busy, "session queue is full (cap reached)")
	case .Max_Claim:       core_viewer_fail(c, req, .Busy, "worker reached max-claim limit")
	case .Not_Found:       core_viewer_fail(c, req, .Not_Found, "no such task")
	case .Already_Claimed: core_viewer_fail(c, req, .Busy, "task is already claimed")
	case .Higher_Urgency:  core_viewer_fail(c, req, .Busy, "a higher-urgency pending task must be claimed first")
	case .Not_Claimer:     core_viewer_fail(c, req, .Forbidden, "only the current claimer may perform that action")
	case .Terminal:        core_viewer_fail(c, req, .Exited, "task has already ended")
	case .Bad_Request:     core_viewer_fail(c, req, .Bad_Request, "invalid queue request")
	}
}
