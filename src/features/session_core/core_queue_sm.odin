package feature_session_core

// Pure per-session queue state machine — 1:1 transliteration of FM-1 Queue.tla.
// Holds no IPC handles and no PTY handles (Q-I3). Every claim belongs to a
// Queue_Worker_Id {session, principal}, never a socket connection (Q-I5).

import "core:strings"
import proto "../session_proto"

CORE_QUEUE_TIMEOUT_MS   :: 30 * 60 * 1000
CORE_QUEUE_LEASE_MS     :: 60 * 1000
CORE_QUEUE_DONE_TTL_MS  :: 10 * 60 * 1000
CORE_QUEUE_MAX_MSGS     :: 1024

Queue_Worker_Id :: struct {
	used:      bool,
	session:   u32,
	principal: Principal,
}

Queue_Message :: struct {
	seq:  u32,
	from: u32,
	text: string,
}

Queue_Task :: struct {
	session:        u32,
	seq:            u32,
	from:           u32,
	by:             Principal, // who created it: it, or control of the session, may cancel it
	state:          proto.Queue_State,
	urgency:        proto.Queue_Urgency,
	done_result:    proto.Queue_Done_Result,
	claimer:        Queue_Worker_Id,
	lease_due_ns:   i64,
	timeout_due_ns: i64,
	finished_ns:    i64,
	messages:       [dynamic]Queue_Message,
}

// Pointer ^Queue_Task hanya sah sampai mutasi q.tasks berikutnya (append
// pada qsm_tell_create atau ordered_remove pada qsm_prune_done dapat
// merealokasi / menggeser elemen). Pemanggil yang butuh tugas setelah
// mutasi harus mencari ulang lewat qsm_find(q, seq).
Session_Queue :: struct {
	session:        u32,
	cap:            u32,
	max_claim:      u32,
	next_seq:       u32,
	accepted_tells: u32,
	lease_ms:       i64,
	tasks:          [dynamic]Queue_Task,
}

Queue_Err :: enum u8 {
	None,
	Empty,
	Too_Large,
	Cap_Full,
	Max_Claim,
	Not_Found,
	Already_Claimed,
	Higher_Urgency,
	Not_Claimer,
	Terminal,
	Bad_Request,
}

qsm_worker_make :: proc(session: u32, principal: Principal) -> Queue_Worker_Id {
	return {used = true, session = session, principal = principal}
}

qsm_worker_eq :: proc(a, b: Queue_Worker_Id) -> bool {
	if !a.used || !b.used do return false
	pa, pb := a.principal, b.principal
	return a.session == b.session && principal_text(&pa) == principal_text(&pb)
}

qsm_is_terminal :: proc(st: proto.Queue_State) -> bool {
	return st == .Done || st == .Cancelled || st == .Timeout
}

qsm_init :: proc(q: ^Session_Queue, session: u32) {
	q^ = {
		session   = session,
		cap       = proto.QUEUE_DEFAULT_CAP,
		max_claim = proto.QUEUE_DEFAULT_MAX_CLAIM,
		next_seq  = 1,
		lease_ms  = CORE_QUEUE_LEASE_MS,
	}
}

qsm_destroy :: proc(q: ^Session_Queue) {
	for &t in q.tasks do _task_free(&t)
	delete(q.tasks)
	q^ = {}
}

qsm_queue_len :: proc(q: ^Session_Queue) -> (n: u32) {
	for &t in q.tasks do if t.state == .Pending || t.state == .Claimed do n += 1
	return
}

qsm_counts :: proc(q: ^Session_Queue) -> (pending, claimed: u32) {
	for &t in q.tasks {
		if t.state == .Pending do pending += 1
		else if t.state == .Claimed do claimed += 1
	}
	return
}

qsm_active_claims :: proc(q: ^Session_Queue, w: Queue_Worker_Id) -> (n: u32) {
	for &t in q.tasks do if t.state == .Claimed && qsm_worker_eq(t.claimer, w) do n += 1
	return
}

qsm_find :: proc(q: ^Session_Queue, seq: u32) -> ^Queue_Task {
	if seq == 0 do return nil
	for &t in q.tasks do if t.seq == seq do return &t
	return nil
}

// qsm_reclaim_expired: LeaseExpire (Q-L1).
qsm_reclaim_expired :: proc(q: ^Session_Queue, now: i64) -> (reclaimed: int) {
	for &t in q.tasks {
		if t.state != .Claimed || now < t.lease_due_ns do continue
		t.state, t.claimer, t.lease_due_ns = .Pending, {}, 0
		reclaimed += 1
	}
	return
}

// qsm_worker_session_ended: HandleWorkerSessionEnd (Q-L1).
qsm_worker_session_ended :: proc(q: ^Session_Queue, worker_session: u32) -> (reclaimed: int) {
	if worker_session == 0 do return 0
	for &t in q.tasks {
		if t.state != .Claimed || !t.claimer.used || t.claimer.session != worker_session do continue
		t.state, t.claimer, t.lease_due_ns = .Pending, {}, 0
		reclaimed += 1
	}
	return
}

// qsm_expire_timeouts: Timeout (Q-L2). Caller runs qsm_reclaim_expired first (~NeedsReclaim).
qsm_expire_timeouts :: proc(q: ^Session_Queue, now: i64) -> (expired: int) {
	for &t in q.tasks {
		if t.state != .Pending && t.state != .Claimed do continue
		if t.timeout_due_ns == 0 || now < t.timeout_due_ns do continue
		t.state, t.claimer, t.lease_due_ns, t.finished_ns = .Timeout, {}, 0, now
		expired += 1
	}
	return
}

qsm_prune_done :: proc(q: ^Session_Queue, now: i64) {
	ttl := i64(CORE_QUEUE_DONE_TTL_MS) * 1_000_000
	for i := len(q.tasks) - 1; i >= 0; i -= 1 {
		t := &q.tasks[i]
		if !qsm_is_terminal(t.state) || t.finished_ns == 0 || now < t.finished_ns + ttl do continue
		_task_free(t)
		ordered_remove(&q.tasks, i)
	}
}

// qsm_make_room drops the task that finished first while the queue holds
// QUEUE_LIST_MAX tasks, so a new one keeps every list answer decodable. Live
// tasks stay under cap (≤ QUEUE_CAP_MAX), so a full queue always has a
// finished task to drop.
qsm_make_room :: proc(q: ^Session_Queue) {
	for len(q.tasks) >= proto.QUEUE_LIST_MAX {
		oldest := -1
		for &t, i in q.tasks {
			if !qsm_is_terminal(t.state) do continue
			if oldest < 0 || t.finished_ns < q.tasks[oldest].finished_ns do oldest = i
		}
		if oldest < 0 do return
		_task_free(&q.tasks[oldest])
		ordered_remove(&q.tasks, oldest)
	}
}

qsm_next_due_ns :: proc(q: ^Session_Queue) -> (due: i64) {
	due = -1
	ttl := i64(CORE_QUEUE_DONE_TTL_MS) * 1_000_000
	for &t in q.tasks {
		if t.state == .Claimed && t.lease_due_ns > 0 do due = _min_due(due, t.lease_due_ns)
		if (t.state == .Pending || t.state == .Claimed) && t.timeout_due_ns > 0 do due = _min_due(due, t.timeout_due_ns)
		if qsm_is_terminal(t.state) && t.finished_ns > 0 do due = _min_due(due, t.finished_ns + ttl)
	}
	return
}

@(private)
_task_free :: proc(t: ^Queue_Task) {
	for m in t.messages do delete(m.text)
	delete(t.messages)
	t.messages = nil
}

@(private)
_append_msg :: proc(t: ^Queue_Task, from: u32, text: string) -> (seq: u32, ok: bool) {
	if len(t.messages) >= CORE_QUEUE_MAX_MSGS do return 0, false
	cleaned := _clean_clone(text)
	seq = u32(len(t.messages)) + 1
	append(&t.messages, Queue_Message{seq = seq, from = from, text = cleaned})
	return seq, true
}

@(private)
_clean_clone :: proc(text: string) -> string {
	buf := make([]u8, len(text), context.temp_allocator)
	n := _clean(buf[:copy(buf, text)])
	return strings.clone(string(buf[:n]))
}

@(private = "file")
_min_due :: proc(a, b: i64) -> i64 { return b if a < 0 || b < a else a }
