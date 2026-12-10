package feature_session_core

// Channel 0 handlers for internal per-session queues:
//   message (Input grant): TELL, QUEUE_CLAIM, QUEUE_RELEASE, QUEUE_SET, QUEUE_UNCLAIM_WAIT
//   observe (Read grant):  QUEUE_LIST, QUEUE_SHOW, QUEUE_WAIT

import proto "../session_proto"
import ipc "../../../packages/ipc"

core_viewer_tell :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Queue_Tell_Request
	if !ipc.request_decode(req, &m, proto.dec_queue_tell_req) do return
	v := core_viewer_of(c, req.peer)
	if v == nil do return
	s := core_queue_session(c, req, m.session, need_live = m.action == .Create)
	if s == nil do return
	from, ok := core_queue_check_from(c, req, v, m.from)
	if !ok do return
	now := _now()
	core_queue_tick(c, s, now)
	if m.action == .Cancel && !core_queue_may_cancel(v, s, m.seq) {
		core_viewer_fail(c, req, .Forbidden, "only the task's sender or a client with control of its session cancels it")
		return
	}
	sender := qsm_worker_make(from, v.principal)
	t, msg_seq, qerr := core_queue_dispatch_tell(s, m, from, sender, now)
	if qerr != .None {
		core_queue_fail_qerr(c, req, qerr)
		return
	}
	if m.action == .Create do core_queue_notify_urgency(s, t)
	core_queue_reply_tell(c, req, t, msg_seq)
	if m.action != .Create do core_queue_wake_waiters(c, t)
	core_queue_wake_claimers(c, s, now) // a new task, or one that ended and left its worker room
	core_row_changed(c, s)
}

core_viewer_queue_list :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Queue_List_Request
	if !ipc.request_decode(req, &m, proto.dec_queue_list_req) do return
	s := core_queue_session(c, req, m.session, need_live = false)
	if s == nil do return
	core_queue_tick(c, s, _now())
	items := make([dynamic]proto.Queue_Task_Summary, 0, len(s.queue.tasks), context.temp_allocator)
	for &t in s.queue.tasks {
		if m.filter_state != 0 && u8(t.state) != m.filter_state do continue
		if m.filter_urgency != 0 && u8(t.urgency) != m.filter_urgency do continue
		append(&items, core_queue_summary(&t))
	}
	w := ipc.wire_writer(c.msg)
	proto.enc_queue_list_res(&w, {session = s.id, cap = s.queue.cap, max_claim = s.queue.max_claim, tasks = items[:]})
	if w.ok do ipc.reply(&c.srv, req^, ipc.wire_bytes_written(&w))
	else do core_viewer_fail(c, req, .Busy, "queue list does not fit in one answer")
}

core_viewer_queue_show :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Queue_Show_Request
	if !ipc.request_decode(req, &m, proto.dec_queue_show_req) do return
	s := core_queue_session(c, req, m.session, need_live = false)
	if s == nil do return
	core_queue_tick(c, s, _now())
	t := qsm_find(&s.queue, m.seq)
	if t == nil {
		core_viewer_fail(c, req, .Not_Found, "no such task")
		return
	}
	msgs := make([dynamic]proto.Queue_Message_View, 0, len(t.messages), context.temp_allocator)
	for msg in t.messages {
		if msg.seq <= m.since_msg do continue
		append(&msgs, proto.Queue_Message_View{seq = msg.seq, from = msg.from, text = msg.text})
	}
	w := ipc.wire_writer(c.msg)
	proto.enc_queue_show_res(&w, {task = core_queue_summary(t), messages = msgs[:]})
	if w.ok do ipc.reply(&c.srv, req^, ipc.wire_bytes_written(&w))
	else do core_viewer_fail(c, req, .Busy, "task thread does not fit in one answer")
}

core_viewer_queue_claim :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Queue_Claim_Request
	if !ipc.request_decode(req, &m, proto.dec_queue_claim_req) do return
	v := core_viewer_of(c, req.peer)
	if v == nil do return
	s := core_queue_session(c, req, m.session, need_live = true)
	if s == nil do return
	wsid, ok := core_queue_check_worker(c, req, v, m.worker_session)
	if !ok do return
	now := _now()
	core_queue_tick(c, s, now)
	worker := qsm_worker_make(wsid, v.principal)
	if qsm_active_claims(&s.queue, worker) >= s.queue.max_claim {
		core_queue_fail_qerr(c, req, .Max_Claim)
		return
	}
	if m.seq > 0 {
		t, qerr := qsm_claim(&s.queue, m.seq, worker, now)
		if qerr != .None {
			core_queue_fail_qerr(c, req, qerr)
			return
		}
		one := [1]proto.Queue_Task_Summary{core_queue_summary(t)}
		_reply_claim(c, req, one[:])
		core_row_changed(c, s)
		return
	}
	buf: [proto.QUEUE_MAX_CLAIM_MAX]proto.Queue_Task_Summary
	if n := _claim_batch(&s.queue, 0, m.max_count, worker, now, buf[:], len(c.msg)); n > 0 {
		_reply_claim(c, req, buf[:n])
		core_row_changed(c, s)
		return
	}
	if m.no_wait {
		core_viewer_fail(c, req, .Timeout, "no pending task in queue")
		return
	}
	if !core_queue_add_claim_wait(c, req, m, worker, now) {
		core_viewer_fail(c, req, .Busy, "too many workers wait to claim")
	}
}

core_viewer_queue_release :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Queue_Release_Request
	if !ipc.request_decode(req, &m, proto.dec_queue_release_req) do return
	v := core_viewer_of(c, req.peer)
	if v == nil do return
	s := core_queue_session(c, req, m.session, need_live = false)
	if s == nil do return
	from, ok := core_queue_check_from(c, req, v, m.worker_session)
	if !ok do return
	now := _now()
	core_queue_tick(c, s, now)
	_, qerr := qsm_release(&s.queue, m.seq, qsm_worker_make(from, v.principal))
	if qerr != .None {
		core_queue_fail_qerr(c, req, qerr)
		return
	}
	_ok(c, req)
	core_queue_wake_claimers(c, s, now)
	core_row_changed(c, s)
}

core_viewer_queue_wait :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Queue_Wait_Request
	if !ipc.request_decode(req, &m, proto.dec_queue_wait_req) do return
	s := core_queue_session(c, req, m.session, need_live = false)
	if s == nil do return
	now := _now()
	core_queue_tick(c, s, now)
	t := qsm_find(&s.queue, m.seq)
	if t == nil {
		core_viewer_fail(c, req, .Not_Found, "no such task")
		return
	}
	since := m.since_msg if m.since_msg > 0 else 1
	ready := qsm_is_terminal(t.state) || (m.wait_for == .Reply && u32(len(t.messages)) > since)
	if ready {
		_reply_wait(c, req, t)
		return
	}
	if !core_queue_add_task_wait(c, req, m, since, now) {
		core_viewer_fail(c, req, .Busy, "too many queue waits")
	}
}

core_viewer_queue_set :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Queue_Set_Request
	if !ipc.request_decode(req, &m, proto.dec_queue_set_req) do return
	s := core_queue_session(c, req, m.session, need_live = true)
	if s == nil do return
	core_queue_tick(c, s, _now())
	if qerr := qsm_set(&s.queue, m.max_claim, m.cap); qerr != .None {
		core_queue_fail_qerr(c, req, qerr)
		return
	}
	_ok(c, req)
	core_queue_wake_claimers(c, s, _now()) // a higher max_claim gives waiting workers room
}

core_viewer_queue_unclaim_wait :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Queue_Unclaim_Wait_Request
	if !ipc.request_decode(req, &m, proto.dec_queue_unclaim_wait) do return
	if !core_queue_unclaim_wait(c, req.peer, m) {
		core_viewer_fail(c, req, .Not_Found, "no such claim wait")
		return
	}
	_ok(c, req)
}
