package feature_session_core_tests

// FM-1 Queue.tla conformance tests (Q-I1..Q-I6, Q-L1, Q-L2) and Review R1.
// Verified by guard-removal mutations: each invariant has a corresponding guard
// whose temporary deletion causes the test to turn red.

import "core:strings"
import "core:testing"
import "core:time"
import core ".."
import proto "../../session_proto"

@(test)
test_Q_I1_single_claimer_per_task :: proc(t: ^testing.T) {
	q: core.Session_Queue
	core.qsm_init(&q, 54)
	defer core.qsm_destroy(&q)
	seq, err := core.qsm_tell_create(&q, 1, .Normal, "compile", 0, 1000)
	testing.expect(t, err == .None && seq > 0, "task created")

	w1 := core.qsm_worker_make(10, {})
	w2 := core.qsm_worker_make(20, {})
	cl1, err1 := core.qsm_claim(&q, seq, w1, 1000)
	testing.expect(t, err1 == .None && cl1 != nil, "w1 claimed")
	testing.expect(t, cl1.state == .Claimed && core.qsm_worker_eq(cl1.claimer, w1))

	cl2, err2 := core.qsm_claim(&q, seq, w2, 1000)
	testing.expect(t, err2 == .Already_Claimed && cl2 == nil, "w2 rejected: single claimer")

	cl3, err3 := core.qsm_claim(&q, 0, w2, 1000)
	testing.expect(t, err3 == .Not_Found && cl3 == nil, "no pending task for w2")
}

@(test)
test_Q_I2_cap_and_max_claim_bounds :: proc(t: ^testing.T) {
	q: core.Session_Queue
	core.qsm_init(&q, 54)
	defer core.qsm_destroy(&q)
	q.cap = 2
	q.max_claim = 1

	s1, e1 := core.qsm_tell_create(&q, 1, .Normal, "task 1", 0, 1000)
	s2, e2 := core.qsm_tell_create(&q, 1, .Normal, "task 2", 0, 1000)
	testing.expect(t, e1 == .None && e2 == .None, "queue filled to cap")

	s3, e3 := core.qsm_tell_create(&q, 1, .Normal, "task 3", 0, 1000)
	testing.expect(t, e3 == .Cap_Full && s3 == 0, "cap reached: tell rejected, not dropped")

	w := core.qsm_worker_make(10, {})
	_, ec1 := core.qsm_claim(&q, s1, w, 1000)
	testing.expect(t, ec1 == .None, "w claimed 1st task")

	_, ec2 := core.qsm_claim(&q, s2, w, 1000)
	testing.expect(t, ec2 == .Max_Claim, "max_claim bound enforced")
}

@(test)
test_Q_I3_message_never_writes_pty :: proc(t: ^testing.T) {
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	v := view_open()
	defer view_close(v)
	sid := view_attached(v, view_sh(v, "/bin/sleep 100"))
	sender: Cli
	if !testing.expect(t, cli_conn(&sender), "sender connected") do return
	defer cli_close(&sender)

	marker := "DO_NOT_WRITE_TO_PTY_TEST_MARKER_999"
	res, _, ok := cli_queue_tell(&sender, {
		session = sid, action = .Create, urgency = .High, text = marker,
	})
	testing.expect(t, ok && res.seq > 0, "tell accepted into queue")

	time.sleep(100 * time.Millisecond)
	snap_res, _, snap_ok := cli_snapshot(sid, 10)
	testing.expect(t, snap_ok, "snapshot taken")
	for r in snap_res.screen {
		for run in r.runs do testing.expect(t, !strings.contains(run.text, marker), "tell payload never entered screen")
	}
	for r in snap_res.history {
		for run in r.runs do testing.expect(t, !strings.contains(run.text, marker), "tell payload never entered history")
	}
}

@(test)
test_Q_I4_terminal_absorbing_and_done_idempotent :: proc(t: ^testing.T) {
	q: core.Session_Queue
	core.qsm_init(&q, 54)
	defer core.qsm_destroy(&q)
	seq, _ := core.qsm_tell_create(&q, 1, .Normal, "build", 0, 1000)
	w := core.qsm_worker_make(10, {})
	_, _ = core.qsm_claim(&q, seq, w, 1000)

	d1, _, err1 := core.qsm_done(&q, seq, 1, w, .Ok, "done", 1000)
	testing.expect(t, err1 == .None && d1.state == .Done && d1.done_result == .Ok)

	d2, _, err2 := core.qsm_done(&q, seq, 1, w, .Ok, "repeat done", 2000)
	testing.expect(t, err2 == .None && d2.state == .Done && d2.done_result == .Ok, "done is idempotent")

	_, _, err_reply := core.qsm_reply(&q, seq, 1, w, "late reply", 3000)
	testing.expect(t, err_reply == .Terminal, "reply rejected on terminal task")

	_, err_cancel := core.qsm_cancel(&q, seq, 3000)
	testing.expect(t, err_cancel == .Terminal, "cancel rejected on terminal task")
	task := core.qsm_find(&q, seq)
	testing.expect(t, task != nil && task.state == .Done, "terminal state is absorbing")
}

@(test)
test_Q_I5_claim_owned_by_worker_session_reconnect :: proc(t: ^testing.T) {
	ti := tiers_start()
	defer testing.expect(t, tiers_stop(ti), "tiers stop")
	v := view_open()
	defer view_close(v)
	lead := view_attached(v, view_sh(v, "/bin/sleep 100"))
	worker_sid := view_attached(v, view_sh(v, "/bin/sleep 100"))

	lead_conn, c1: Cli
	if !testing.expect(t, cli_conn(&lead_conn) && cli_conn(&c1), "conns") do return
	defer cli_close(&lead_conn)

	res, _, ok := cli_queue_tell(&lead_conn, {
		session = lead, action = .Create, urgency = .Normal, text = "task to claim",
	})
	testing.expect(t, ok && res.seq > 0, "tell created")

	cl_res, _, cl_ok := cli_queue_claim(&c1, {
		session = lead, seq = res.seq, worker_session = worker_sid, max_count = 1,
	})
	testing.expect(t, cl_ok && len(cl_res.tasks) == 1, "claimed by c1")
	testing.expect_value(t, cl_res.tasks[0].claimer_session, worker_sid)

	cli_close(&c1)

	p_cnt, c_cnt, cnt_ok := cli_queue_counts(lead)
	testing.expect(t, cnt_ok && c_cnt == 1, "disconnect did not release claim (owned by session)")

	c2: Cli
	if !testing.expect(t, cli_conn(&c2), "reconnected client c2") do return
	defer cli_close(&c2)

	rep, _, rep_ok := cli_queue_tell(&c2, {
		session = lead, seq = res.seq, from = worker_sid, action = .Reply, text = "50%",
	})
	testing.expect(t, rep_ok && rep.msg_seq > 1, "reply from reconnected session")

	done, _, done_ok := cli_queue_tell(&c2, {
		session = lead, seq = res.seq, from = worker_sid, action = .Done_Ok, text = "finished",
	})
	testing.expect(t, done_ok && done.state == .Done, "done by reconnected session")
}

@(test)
test_Q_I6_urgency_priority_order :: proc(t: ^testing.T) {
	q: core.Session_Queue
	core.qsm_init(&q, 54)
	defer core.qsm_destroy(&q)
	s_low, _ := core.qsm_tell_create(&q, 1, .Low, "low", 0, 1000)
	s_norm, _ := core.qsm_tell_create(&q, 1, .Normal, "norm", 0, 1000)
	s_crit, _ := core.qsm_tell_create(&q, 1, .Critical, "crit", 0, 1000)
	s_high, _ := core.qsm_tell_create(&q, 1, .High, "high", 0, 1000)

	w := core.qsm_worker_make(10, {})
	_, err_spec := core.qsm_claim(&q, s_low, w, 1000)
	testing.expect(t, err_spec == .Higher_Urgency, "cannot claim low while higher is pending")

	c1, _ := core.qsm_claim(&q, 0, w, 1000)
	testing.expect_value(t, c1.seq, s_crit)
	c2, _ := core.qsm_claim(&q, 0, w, 1000)
	testing.expect_value(t, c2.seq, s_high)
	c3, _ := core.qsm_claim(&q, 0, w, 1000)
	testing.expect_value(t, c3.seq, s_norm)
	c4, _ := core.qsm_claim(&q, 0, w, 1000)
	testing.expect_value(t, c4.seq, s_low)
}

@(test)
test_Q_L1_lease_expiry_and_worker_end_reclaims_to_pending :: proc(t: ^testing.T) {
	q: core.Session_Queue
	core.qsm_init(&q, 54)
	defer core.qsm_destroy(&q)
	seq, _ := core.qsm_tell_create(&q, 1, .Normal, "task", 0, 1000)
	w := core.qsm_worker_make(10, {})
	cl, _ := core.qsm_claim(&q, seq, w, 1000)
	testing.expect_value(t, cl.state, proto.Queue_State.Claimed)

	now_expired := 1000 + i64(core.CORE_QUEUE_LEASE_MS) * 1_000_000 + 10
	reclaimed := core.qsm_reclaim_expired(&q, now_expired)
	testing.expect_value(t, int(reclaimed), 1)
	task := core.qsm_find(&q, seq)
	testing.expect(t, task != nil && task.state == .Pending && !task.claimer.used, "lease expired -> pending")

	cl2, _ := core.qsm_claim(&q, seq, w, now_expired)
	testing.expect_value(t, cl2.state, proto.Queue_State.Claimed)

	ended := core.qsm_worker_session_ended(&q, 10)
	testing.expect_value(t, int(ended), 1)
	task = core.qsm_find(&q, seq)
	testing.expect(t, task != nil && task.state == .Pending && !task.claimer.used, "worker session ended -> pending")
}

@(test)
test_Q_L2_timeout_progresses_to_terminal :: proc(t: ^testing.T) {
	q: core.Session_Queue
	core.qsm_init(&q, 54)
	defer core.qsm_destroy(&q)
	now := i64(1000 * 1_000_000)
	seq, _ := core.qsm_tell_create(&q, 1, .Normal, "quick deadline", 100, now)
	task := core.qsm_find(&q, seq)
	testing.expect(t, task != nil && task.state == .Pending, "task created pending")

	core.qsm_expire_timeouts(&q, 1050 * 1_000_000)
	task = core.qsm_find(&q, seq)
	testing.expect_value(t, task.state, proto.Queue_State.Pending)

	core.qsm_expire_timeouts(&q, 1101 * 1_000_000)
	task = core.qsm_find(&q, seq)
	testing.expect_value(t, task.state, proto.Queue_State.Timeout)
	testing.expect(t, core.qsm_is_terminal(task.state), "timeout reached terminal absorbing state")
}
