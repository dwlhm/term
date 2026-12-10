package feature_session_core

// Core queue waiters, urgency notifications (same ss.Notify_Event path as
// OSC 9/777), and wake helpers. Never touches the PTY (Q-I3).

import "core:fmt"
import "core:strings"
import ss "../../../packages/state_sync"
import proto "../session_proto"
import ipc "../../../packages/ipc"

CORE_MAX_WORKERS      :: 64
CORE_MAX_RESULT_WAITS :: 64

Request_Counts :: struct { pending, claimed: u32 }

Core_Claim_Wait :: struct {
	used:      bool,
	session:   u32,
	seq:       u32,
	max_count: u32,
	worker:    Queue_Worker_Id,
	req:       ipc.Request,
	due_ns:    i64,
}

Core_Task_Wait :: struct {
	used:      bool,
	session:   u32,
	seq:       u32,
	since_msg: u32,
	wait_for:  proto.Queue_Wait_For,
	req:       ipc.Request,
	due_ns:    i64,
}

Core_Requests :: struct {
	claim_waits: [CORE_MAX_WORKERS]Core_Claim_Wait,
	task_waits:  [CORE_MAX_RESULT_WAITS]Core_Task_Wait,
}

core_requests_init :: proc(q: ^Core_Requests) {
	q^ = {}
}

core_requests_destroy :: proc(q: ^Core_Requests) {
	q^ = {}
}

core_requests_counts :: proc(c: ^Core, sid: u32) -> (n: Request_Counts) {
	s := core_session_find(c, sid)
	if s == nil do return
	n.pending, n.claimed = qsm_counts(&s.queue)
	return
}

core_queue_summary :: proc(t: ^Queue_Task) -> proto.Queue_Task_Summary {
	p := t.claimer.principal
	first := t.messages[0].text if len(t.messages) > 0 else ""
	return {
		session           = t.session,
		seq               = t.seq,
		from              = t.from,
		state             = t.state,
		urgency           = t.urgency,
		done_result       = t.done_result,
		claimer_session   = t.claimer.session if t.claimer.used else 0,
		claimer_principal = principal_text(&p) if t.claimer.used else "",
		msg_count         = u32(len(t.messages)),
		text              = first,
	}
}

// core_queue_notify_urgency sends Normal/High/Critical task arrivals through
// the exact ss.Notify_Event channel used by OSC 9/777 (Low is silent).
core_queue_notify_urgency :: proc(s: ^Core_Session, t: ^Queue_Task) {
	if t.urgency == .Low do return
	has_sync := false
	for &a in s.attaches do if a.used && a.sync != nil { has_sync = true; break }
	if !has_sync do return
	body := t.messages[0].text if len(t.messages) > 0 else ""
	if len(body) > 256 do body = body[:256]
	title := fmt.tprintf("queue %d#%d [%s]", t.session, t.seq, proto.queue_urgency_name(t.urgency))
	for &a in s.attaches {
		if !a.used || a.sync == nil do continue
		append(&a.events, ss.Notify_Event{title = strings.clone(title), body = strings.clone(body)})
	}
	s.gen += 1
}

// core_queue_add_claim_wait registers a blocking queue claim.
core_queue_add_claim_wait :: proc(c: ^Core, req: ^ipc.Request, m: proto.Queue_Claim_Request, worker: Queue_Worker_Id, now: i64) -> bool {
	for &w in c.requests.claim_waits {
		if w.used do continue
		due := now + i64(m.timeout_ms) * 1_000_000 if m.timeout_ms > 0 else 0
		w = {used = true, session = m.session, seq = m.seq, max_count = max(u32(1), m.max_count), worker = worker, req = req^, due_ns = due}
		return true
	}
	return false
}

// core_queue_add_task_wait registers a blocking queue wait.
core_queue_add_task_wait :: proc(c: ^Core, req: ^ipc.Request, m: proto.Queue_Wait_Request, since_msg: u32, now: i64) -> bool {
	for &w in c.requests.task_waits {
		if w.used do continue
		due := now + i64(m.timeout_ms) * 1_000_000 if m.timeout_ms > 0 else 0
		w = {used = true, session = m.session, seq = m.seq, since_msg = since_msg, wait_for = m.wait_for, req = req^, due_ns = due}
		return true
	}
	return false
}

// core_queue_unclaim_wait withdraws a waiting claim of peer.
core_queue_unclaim_wait :: proc(c: ^Core, peer: ipc.Peer, m: proto.Queue_Unclaim_Wait_Request) -> bool {
	for &w in c.requests.claim_waits {
		if !w.used || w.session != m.session || w.req.peer != peer || ipc.request_ticket(w.req) != ipc.Ticket(m.req) do continue
		core_viewer_fail(c, &w.req, .Not_Found, "the worker stopped waiting")
		w = {}
		return true
	}
	return false
}

// core_queue_wake_claimers delivers newly pending tasks to waiting claimers.
core_queue_wake_claimers :: proc(c: ^Core, s: ^Core_Session, now: i64) {
	claimed_buf: [proto.QUEUE_MAX_CLAIM_MAX]proto.Queue_Task_Summary
	for &w in c.requests.claim_waits {
		if !w.used || w.session != s.id do continue
		if w.worker.session != 0 {
			ws := core_session_find(c, w.worker.session)
			if ws == nil || ws.exited {
				core_viewer_fail(c, &w.req, .Exited, "worker session has exited")
				w = {}
				continue
			}
		}
		if !core_wait_allowed(c, &w.req, .Message, s) { // before any task is claimed for it
			w = {}
			continue
		}
		n := _claim_batch(&s.queue, w.seq, w.max_count, w.worker, now, claimed_buf[:], len(c.msg))
		if n == 0 do continue
		_reply_claim(c, &w.req, claimed_buf[:n])
		w = {}
		core_row_changed(c, s)
	}
}

// core_queue_wake_waiters resolves waiting queue wait requests for task t.
core_queue_wake_waiters :: proc(c: ^Core, t: ^Queue_Task) {
	msg_count := u32(len(t.messages))
	terminal := qsm_is_terminal(t.state)
	for &w in c.requests.task_waits {
		if !w.used || w.session != t.session || w.seq != t.seq do continue
		ready := terminal || (w.wait_for == .Reply && msg_count > w.since_msg)
		if !ready do continue
		if s := core_session_find(c, t.session); s == nil || core_wait_allowed(c, &w.req, .Observe, s) do _reply_wait(c, &w.req, t)
		w = {}
	}
}

@(private)
_claim_batch :: proc(
	q: ^Session_Queue,
	seq, want: u32,
	worker: Queue_Worker_Id,
	now: i64,
	out: []proto.Queue_Task_Summary,
	room: int, // the answer's bytes: a task claimed is a task the claimer is told of
) -> (n: int) {
	limit := int(min(max(u32(1), want), u32(len(out))))
	if seq > 0 do limit = 1
	used := 4 // the count
	for n < limit {
		next, err := qsm_claim_next(q, seq, worker, now)
		if err != .None do break
		as_claimed := next^
		as_claimed.claimer = worker
		size := proto.queue_task_summary_size(core_queue_summary(&as_claimed))
		if used + size > room do break
		t, _ := qsm_claim(q, seq, worker, now)
		out[n] = core_queue_summary(t)
		used += size
		n += 1
	}
	return
}

@(private)
_reply_claim :: proc(c: ^Core, req: ^ipc.Request, tasks: []proto.Queue_Task_Summary) {
	w := ipc.wire_writer(c.msg)
	proto.enc_queue_claim_res(&w, {tasks = tasks})
	if w.ok do ipc.reply(&c.srv, req^, ipc.wire_bytes_written(&w))
	else do core_viewer_fail(c, req, .Busy, "claimed tasks do not fit in one answer")
}

@(private)
_reply_wait :: proc(c: ^Core, req: ^ipc.Request, t: ^Queue_Task) {
	res := proto.Queue_Wait_Result{task = core_queue_summary(t)}
	if len(t.messages) > 0 {
		last := t.messages[len(t.messages) - 1]
		res.last_msg_seq, res.last_msg_from, res.last_msg_text = last.seq, last.from, last.text
	}
	w := ipc.wire_writer(c.msg)
	proto.enc_queue_wait_res(&w, res)
	if w.ok do ipc.reply(&c.srv, req^, ipc.wire_bytes_written(&w))
	else do core_viewer_fail(c, req, .Busy, "wait answer does not fit in one frame")
}
