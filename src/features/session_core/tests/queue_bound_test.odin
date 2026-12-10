package feature_session_core_tests

// A queue never holds more tasks, live and finished, than one QUEUE_LIST
// answer carries: finished tasks within their TTL used to pile up past what
// a client decodes.

import "core:testing"
import core ".."
import proto "../../session_proto"
import ipc "../../../../packages/ipc"

@(test)
test_queue_keeps_every_list_answer_decodable :: proc(t: ^testing.T) {
	q: core.Session_Queue
	core.qsm_init(&q, 54)
	defer core.qsm_destroy(&q)
	now := i64(1000)
	for _ in 0 ..< proto.QUEUE_LIST_MAX + 100 {
		seq, err := core.qsm_tell_create(&q, 1, .Normal, "build", 0, now)
		if !testing.expect_value(t, err, core.Queue_Err.None) do return
		_, cerr := core.qsm_cancel(&q, seq, now)
		if !testing.expect_value(t, cerr, core.Queue_Err.None) do return
		now += 1
	}
	live, _ := core.qsm_tell_create(&q, 1, .Normal, "still pending", 0, now)
	testing.expect(t, live > 0, "a live task still fits after the finished ones")
	testing.expect(t, len(q.tasks) <= proto.QUEUE_LIST_MAX, "the queue stays within one list answer")
	testing.expect(t, core.qsm_find(&q, live) != nil, "the new task is kept")
	testing.expect(t, core.qsm_find(&q, 1) == nil, "the task that finished first is dropped first")

	items := make([]proto.Queue_Task_Summary, len(q.tasks), context.temp_allocator)
	for &task, i in q.tasks do items[i] = core.core_queue_summary(&task)
	buf := make([]u8, 1 << 20, context.temp_allocator)
	w := ipc.wire_writer(buf)
	proto.enc_queue_list_res(&w, {session = 54, cap = q.cap, max_claim = q.max_claim, tasks = items})
	testing.expect(t, w.ok, "the answer is written")
	r := ipc.wire_reader(ipc.wire_bytes_written(&w))
	res := proto.dec_queue_list_res(&r)
	testing.expect(t, r.ok, "a client decodes the answer")
	testing.expect_value(t, len(res.tasks), len(q.tasks))
}
