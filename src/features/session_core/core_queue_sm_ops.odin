package feature_session_core

// Queue state machine transitions (Tell, Reply/Extend, Claim, Release, Done,
// Cancel, Set) enforcing FM-1 invariants Q-I1..Q-I6.

import proto "../session_proto"

// qsm_tell_create: TellAccept / TellRejectFull (Q-I2). Mengembalikan seq tugas
// dan error status; pemanggil yang butuh tugas mencari lewat qsm_find.
qsm_tell_create :: proc(
	q: ^Session_Queue,
	from: u32,
	urgency: proto.Queue_Urgency,
	text: string,
	timeout_ms: u32,
	now: i64,
) -> (seq: u32, err: Queue_Err) {
	if !_has_visible(text) do return 0, .Empty
	if len(text) > proto.QUEUE_TEXT_MAX do return 0, .Too_Large
	if qsm_queue_len(q) >= q.cap do return 0, .Cap_Full
	urg := urgency if urgency >= .Low && urgency <= .Critical else .Normal
	ms := i64(timeout_ms) if timeout_ms > 0 else i64(CORE_QUEUE_TIMEOUT_MS)
	seq = q.next_seq
	for _ in 0 ..< len(q.tasks) + 2 { // 0 is no task; a wrapped counter skips live ones
		if seq != 0 && qsm_find(q, seq) == nil do break
		seq += 1
	}
	q.next_seq = seq + 1
	q.accepted_tells += 1
	task := Queue_Task{
		session        = q.session,
		seq            = seq,
		from           = from,
		state          = .Pending,
		urgency        = urg,
		timeout_due_ns = now + ms * 1_000_000,
	}
	_, _ = _append_msg(&task, from, text)
	qsm_make_room(q)
	append(&q.tasks, task)
	return seq, .None
}

// qsm_reply: Reply + Extend (message from claimer extends its lease).
qsm_reply :: proc(
	q: ^Session_Queue,
	seq, from: u32,
	sender: Queue_Worker_Id,
	text: string,
	now: i64,
) -> (^Queue_Task, u32, Queue_Err) {
	if !_has_visible(text) do return nil, 0, .Empty
	if len(text) > proto.QUEUE_TEXT_MAX do return nil, 0, .Too_Large
	t := qsm_find(q, seq)
	if t == nil do return nil, 0, .Not_Found
	if qsm_is_terminal(t.state) do return nil, 0, .Terminal
	msg_seq, ok := _append_msg(t, from, text)
	if !ok do return nil, 0, .Cap_Full
	if t.state == .Claimed && qsm_worker_eq(t.claimer, sender) && now < t.lease_due_ns {
		t.lease_due_ns = now + q.lease_ms * 1_000_000
	}
	return t, msg_seq, .None
}

// qsm_claim: Claim highest-urgency pending (seq == 0) or specific seq (Q-I1, Q-I2, Q-I6).
qsm_claim :: proc(q: ^Session_Queue, seq: u32, worker: Queue_Worker_Id, now: i64) -> (^Queue_Task, Queue_Err) {
	t, err := qsm_claim_next(q, seq, worker, now)
	if err != .None do return nil, err
	t.state, t.claimer, t.lease_due_ns = .Claimed, worker, now + q.lease_ms * 1_000_000
	return t, .None
}

// qsm_claim_next: the task qsm_claim would claim now, left as it is (a
// caller sizes its answer before anything changes); nil and why when none.
qsm_claim_next :: proc(q: ^Session_Queue, seq: u32, worker: Queue_Worker_Id, now: i64) -> (^Queue_Task, Queue_Err) {
	if !worker.used do return nil, .Bad_Request
	if qsm_active_claims(q, worker) >= q.max_claim do return nil, .Max_Claim
	if seq > 0 do return _next_specific(q, seq, now)
	return _next_highest(q, now)
}

@(private = "file")
_next_specific :: proc(q: ^Session_Queue, seq: u32, now: i64) -> (^Queue_Task, Queue_Err) {
	t := qsm_find(q, seq)
	if t == nil do return nil, .Not_Found
	if qsm_is_terminal(t.state) do return nil, .Terminal
	if t.state != .Pending || t.claimer.used do return nil, .Already_Claimed
	if t.timeout_due_ns > 0 && now >= t.timeout_due_ns do return nil, .Terminal
	for &other in q.tasks {
		if other.state == .Pending && u8(other.urgency) > u8(t.urgency) do return nil, .Higher_Urgency
	}
	return t, .None
}

@(private = "file")
_next_highest :: proc(q: ^Session_Queue, now: i64) -> (^Queue_Task, Queue_Err) {
	best: ^Queue_Task
	for &t in q.tasks {
		if t.state != .Pending || t.claimer.used do continue
		if t.timeout_due_ns > 0 && now >= t.timeout_due_ns do continue
		if best == nil || u8(t.urgency) > u8(best.urgency) do best = &t
	}
	if best == nil do return nil, .Not_Found
	return best, .None
}

// qsm_release: Release claimed task back to pending (claimer only).
qsm_release :: proc(q: ^Session_Queue, seq: u32, worker: Queue_Worker_Id) -> (^Queue_Task, Queue_Err) {
	t := qsm_find(q, seq)
	if t == nil do return nil, .Not_Found
	if t.state != .Claimed do return nil, .Not_Claimer
	if !qsm_worker_eq(t.claimer, worker) do return nil, .Not_Claimer
	t.state, t.claimer, t.lease_due_ns = .Pending, {}, 0
	return t, .None
}

// qsm_done: Done(ok|fail) — idempotent once Done, absorbing on terminal (Q-I4).
qsm_done :: proc(
	q: ^Session_Queue,
	seq, from: u32,
	worker: Queue_Worker_Id,
	res: proto.Queue_Done_Result,
	text: string,
	now: i64,
) -> (^Queue_Task, u32, Queue_Err) {
	if res != .Ok && res != .Fail do return nil, 0, .Bad_Request
	if len(text) > proto.QUEUE_TEXT_MAX do return nil, 0, .Too_Large
	t := qsm_find(q, seq)
	if t == nil do return nil, 0, .Not_Found
	if t.state == .Done do return t, 0, .None // idempotent (Q-I4)
	if qsm_is_terminal(t.state) do return nil, 0, .Terminal // absorbing (Q-I4)
	if t.state != .Claimed || !qsm_worker_eq(t.claimer, worker) || now >= t.lease_due_ns {
		return nil, 0, .Not_Claimer
	}
	msg_seq: u32
	if _has_visible(text) do msg_seq, _ = _append_msg(t, from, text)
	t.state, t.done_result = .Done, res
	t.claimer, t.lease_due_ns, t.finished_ns = {}, 0, now
	return t, msg_seq, .None
}

// qsm_cancel: Cancel pending or claimed task; absorbing on terminal (Q-I4).
qsm_cancel :: proc(q: ^Session_Queue, seq: u32, now: i64) -> (^Queue_Task, Queue_Err) {
	t := qsm_find(q, seq)
	if t == nil do return nil, .Not_Found
	if qsm_is_terminal(t.state) do return nil, .Terminal
	t.state, t.claimer, t.lease_due_ns, t.finished_ns = .Cancelled, {}, 0, now
	return t, .None
}

// qsm_set: configure max_claim and/or cap without violating Q-I2 bounds.
qsm_set :: proc(q: ^Session_Queue, max_claim, cap: u32) -> Queue_Err {
	if max_claim == 0 && cap == 0 do return .Bad_Request
	if max_claim > proto.QUEUE_MAX_CLAIM_MAX || cap > proto.QUEUE_CAP_MAX do return .Bad_Request
	if cap > 0 && cap < qsm_queue_len(q) do return .Cap_Full
	if max_claim > 0 && _max_worker_claims(q) > max_claim do return .Max_Claim
	if max_claim > 0 do q.max_claim = max_claim
	if cap > 0 do q.cap = cap
	return .None
}

@(private = "file")
_max_worker_claims :: proc(q: ^Session_Queue) -> (peak: u32) {
	for &t in q.tasks {
		if t.state != .Claimed do continue
		c := qsm_active_claims(q, t.claimer)
		if c > peak do peak = c
	}
	return
}
