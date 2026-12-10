package feature_session_core_tests

// Queue liveness (QueueSM.tla NoLostWakeup and friends): a claim wait never
// sits while its worker has room and a task is pending; a session that ended
// is never handed a task back; a claim never takes more tasks than its answer
// carries.

import "core:strings"
import "core:testing"
import "core:time"
import core ".."
import proto "../../session_proto"
import session "../../session"
import ipc "../../../../packages/ipc"

// _queue_core: a core with one local client (viewer 0) and sessions 1..n,
// each with a queue; no holder.
@(private = "file")
_queue_core :: proc(n: int) -> ^core.Core {
	c := core.core_new()
	c.viewers[0] = {used = true, contract = core.CORE_CONTRACT_LOCAL, guest_kind = .Local, local = true, principal = core.principal_of(core.CORE_PRINCIPAL_LOCAL)}
	// Set up as _session_new does, so core_destroy frees only what was made.
	for i in 0 ..< n {
		s := &c.sessions[i]
		s.used, s.id, s.holder, s.sm = true, u32(i + 1), -1, core.sm_init()
		core.pixel_cache_init(&s.px_cache)
		core.qsm_init(&s.queue, s.id)
		core.core_block_init(&s.block, context.allocator)
		s.sess = session.session_create({cols = 80, rows = 24}, s.id, {})
	}
	return c
}

@(private = "file")
_call :: proc(c: ^core.Core, kind: u8, body: []u8, h: proc(c: ^core.Core, r: ^ipc.Request), id: u32 = 0) {
	req := ipc.Request{kind = kind, _req = id, _body = body}
	h(c, &req)
}

@(private = "file")
_claim_wait :: proc(c: ^core.Core, id: u32) {
	b: [64]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_claim_req(&w, {session = 1, max_count = 1}) // waits, no deadline
	_call(c, proto.MSG_QUEUE_CLAIM, ipc.wire_bytes_written(&w), core.core_viewer_queue_claim, id)
}

@(private = "file")
_tell :: proc(c: ^core.Core, m: proto.Queue_Tell_Request) {
	buf := make([]u8, 64 * 1024, context.temp_allocator)
	w := ipc.wire_writer(buf)
	proto.enc_queue_tell_req(&w, m)
	_call(c, proto.MSG_TELL, ipc.wire_bytes_written(&w), core.core_viewer_tell, 99)
}

@(private = "file")
_waiting :: proc(c: ^core.Core) -> (n: int) {
	for &w in c.requests.claim_waits do if w.used do n += 1
	return
}

// A worker with max_claim 1 waits twice: the first wait gets A, the second
// has no room. Ending A (Done, Cancel, or its timeout) gives it room, and B
// is pending: the second wait must get B.
@(test)
test_ending_a_task_wakes_a_claim_wait_with_room :: proc(t: ^testing.T) {
	for end in ([]string{"done", "cancel", "timeout"}) {
		c := _queue_core(1)
		defer core.core_destroy(c)
		s := &c.sessions[0]
		_ = core.qsm_set(&s.queue, 1, 0)
		_claim_wait(c, 1)
		_claim_wait(c, 2)
		_tell(c, {session = 1, action = .Create, urgency = .Normal, text = "A", timeout_ms = 50 if end == "timeout" else 0})
		_tell(c, {session = 1, action = .Create, urgency = .Normal, text = "B"})
		switch end {
		case "done":   _tell(c, {session = 1, seq = 1, action = .Done_Ok, text = "ok"})
		case "cancel": _tell(c, {session = 1, seq = 1, action = .Cancel})
		case "timeout":
			time.sleep(80 * time.Millisecond)
			core.core_requests_due(c, time.tick_now()._nsec)
		}
		pending, claimed := core.qsm_counts(&s.queue)
		testing.expectf(t, pending == 0 && claimed == 1 && _waiting(c) == 0, "%s: B goes to the waiting worker (pending %d, claimed %d, waits %d)", end, pending, claimed, _waiting(c))
	}
}

// Raising max_claim gives a waiting worker room too.
@(test)
test_raising_max_claim_wakes_a_claim_wait :: proc(t: ^testing.T) {
	c := _queue_core(1)
	defer core.core_destroy(c)
	s := &c.sessions[0]
	_ = core.qsm_set(&s.queue, 1, 0)
	_claim_wait(c, 1)
	_claim_wait(c, 2)
	_tell(c, {session = 1, action = .Create, urgency = .Normal, text = "A"})
	_tell(c, {session = 1, action = .Create, urgency = .Normal, text = "B"})
	b: [32]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_set_req(&w, {session = 1, max_claim = 2})
	_call(c, proto.MSG_QUEUE_SET, ipc.wire_bytes_written(&w), core.core_viewer_queue_set)
	pending, claimed := core.qsm_counts(&s.queue)
	testing.expectf(t, pending == 0 && claimed == 2 && _waiting(c) == 0, "B goes to the waiting worker (pending %d, claimed %d)", pending, claimed)
}

// A worker session that ends gets none of its tasks back: its own claim
// waits end first.
@(test)
test_an_ended_worker_is_not_handed_its_task_back :: proc(t: ^testing.T) {
	c := _queue_core(2)
	defer core.core_destroy(c)
	target := &c.sessions[0]
	now := time.tick_now()._nsec
	seq, _ := core.qsm_tell_create(&target.queue, 0, .Normal, "job", 0, now)
	worker := core.qsm_worker_make(2, core.principal_of(core.CORE_PRINCIPAL_LOCAL))
	_, err := core.qsm_claim(&target.queue, 0, worker, now)
	if !testing.expect_value(t, err, core.Queue_Err.None) do return
	req: ipc.Request
	testing.expect(t, core.core_queue_add_claim_wait(c, &req, {session = 1, worker_session = 2, max_count = 1}, worker, now), "the worker waits for more")
	core.core_requests_session_gone(c, 2)
	task := core.qsm_find(&target.queue, seq)
	testing.expectf(t, task.state == .Pending && !task.claimer.used, "the task is pending again, not claimed by the ended worker: %v", task.state)
	testing.expect_value(t, _waiting(c), 0)
}

// A claim takes only as many tasks as its answer carries: 64 tasks of the
// largest text do not fit one answer, and none of the rest is claimed.
@(test)
test_a_claim_takes_only_what_its_answer_carries :: proc(t: ^testing.T) {
	c := _queue_core(1)
	defer core.core_destroy(c)
	s := &c.sessions[0]
	_ = core.qsm_set(&s.queue, proto.QUEUE_MAX_CLAIM_MAX, 0)
	text := strings.repeat("a", proto.QUEUE_TEXT_MAX, context.temp_allocator)
	for _ in 0 ..< proto.QUEUE_MAX_CLAIM_MAX do _tell(c, {session = 1, action = .Create, urgency = .Normal, text = text})
	b: [64]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_claim_req(&w, {session = 1, max_count = proto.QUEUE_MAX_CLAIM_MAX, no_wait = true})
	_call(c, proto.MSG_QUEUE_CLAIM, ipc.wire_bytes_written(&w), core.core_viewer_queue_claim)
	_, claimed := core.qsm_counts(&s.queue)
	sums := make([dynamic]proto.Queue_Task_Summary, context.temp_allocator)
	for &task in s.queue.tasks do if task.state == .Claimed do append(&sums, core.core_queue_summary(&task))
	ww := ipc.wire_writer(c.msg)
	proto.enc_queue_claim_res(&ww, {tasks = sums[:]})
	testing.expectf(t, claimed > 0 && ww.ok, "the %d claimed tasks fit one answer", claimed)
}
