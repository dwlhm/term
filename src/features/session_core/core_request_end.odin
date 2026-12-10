package feature_session_core

// Queue lifecycle hooks: worker/target session end (Q-L1), client disconnect
// (Q-I5: claims survive!), lease/task deadlines (Q-L1, Q-L2), and poll timer.

import ipc "../../../packages/ipc"

// core_requests_session_gone: sid exited or was removed.
// 1. Any task claimed by worker session sid returns to Pending (Q-L1).
// 2. Waiting claimers of worker session sid fail with Exited.
// 3. Target session sid's own active tasks are cancelled and waiters woken.
core_requests_session_gone :: proc(c: ^Core, sid: u32) {
	now := _now()
	// Its waits end first: the claims handed back below must not go to it.
	for &w in c.requests.claim_waits {
		if !w.used do continue
		if w.session == sid || w.worker.session == sid {
			core_viewer_fail(c, &w.req, .Exited, "the session ended")
			w = {}
		}
	}
	for &s in c.sessions {
		if !s.used || s.id == sid do continue
		if qsm_worker_session_ended(&s.queue, sid) > 0 {
			core_queue_wake_claimers(c, &s, now)
			core_row_changed(c, &s)
		}
	}
	if s := core_session_find(c, sid); s != nil {
		for &t in s.queue.tasks {
			if qsm_is_terminal(t.state) do continue
			t.state, t.claimer, t.lease_due_ns, t.finished_ns = .Cancelled, {}, 0, now
			core_queue_wake_waiters(c, &t)
		}
	}
}

// core_requests_viewer_gone: a connection closed. Its pending blocking waits
// are dropped, while claimed tasks stay claimed by the worker's session (Q-I5).
core_requests_viewer_gone :: proc(c: ^Core, peer: ipc.Peer) {
	for &w in c.requests.claim_waits do if w.used && w.req.peer == peer do w = {}
	for &w in c.requests.task_waits do if w.used && w.req.peer == peer do w = {}
}

// core_requests_due reclaims expired leases (Q-L1), expires timed-out tasks
// (Q-L2), prunes old terminal tasks, and fails timed-out waits.
core_requests_due :: proc(c: ^Core, now: i64) {
	for &s in c.sessions {
		if !s.used do continue
		reclaimed := qsm_reclaim_expired(&s.queue, now)
		expired := qsm_expire_timeouts(&s.queue, now)
		qsm_prune_done(&s.queue, now)
		if expired > 0 {
			for &t in s.queue.tasks do if t.state == .Timeout do core_queue_wake_waiters(c, &t)
		}
		if reclaimed > 0 || expired > 0 do core_queue_wake_claimers(c, &s, now) // an expired claim left its worker room
		if reclaimed > 0 || expired > 0 do core_row_changed(c, &s)
	}
	for &w in c.requests.claim_waits {
		if !w.used || w.due_ns == 0 || now < w.due_ns do continue
		core_viewer_fail(c, &w.req, .Timeout, "no task came in time")
		w = {}
	}
	for &w in c.requests.task_waits {
		if !w.used || w.due_ns == 0 || now < w.due_ns do continue
		core_viewer_fail(c, &w.req, .Timeout, "timed out waiting for task")
		w = {}
	}
}

// core_requests_next_ns: nearest queue or wait deadline (-1 = none).
core_requests_next_ns :: proc(c: ^Core) -> (due: i64) {
	due = -1
	for &s in c.sessions {
		if !s.used do continue
		if d := qsm_next_due_ns(&s.queue); d >= 0 do due = _earliest_due(due, d)
	}
	for &w in c.requests.claim_waits do if w.used && w.due_ns > 0 do due = _earliest_due(due, w.due_ns)
	for &w in c.requests.task_waits do if w.used && w.due_ns > 0 do due = _earliest_due(due, w.due_ns)
	return
}

@(private = "file")
_earliest_due :: proc(a, b: i64) -> i64 { return b if a < 0 || b < a else a }
