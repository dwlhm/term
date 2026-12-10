package feature_program

// Native ops for the internal per-session queue (G5: one definition per catalog verb).

import proto "../session_proto"
import ipc "../../../packages/ipc"
import lua "../../platform/lua"

op_start_tell :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	sid := u32(field_num(L, 2, "session"))
	if sid == 0 do return {}, "tell takes a session or task"
	seq := u32(field_num(L, 2, "seq"))
	action, act_ok := _tell_action(field_str(L, 2, "action"))
	if !act_ok do return {}, "tell: invalid action"
	urg := proto.Queue_Urgency.Normal
	if u_str := field_str(L, 2, "urgency"); len(u_str) > 0 {
		u, u_ok := proto.queue_urgency_parse(u_str)
		if !u_ok do return {}, "tell: urgency must be low|normal|high|critical"
		urg = u
	}
	text := field_str(L, 2, "text")
	if len(text) > proto.QUEUE_TEXT_MAX do return {}, "tell: text exceeds 16 KiB"
	timeout := field_num(L, 2, "timeout")
	if timeout < 0 do return {}, "tell: timeout is ≥ 0"
	msg := make([]u8, len(text) + 64, context.temp_allocator)
	w := ipc.wire_writer(msg)
	proto.enc_queue_tell_req(&w, {
		session = sid, seq = seq, from = pg.opts.session,
		action = action, urgency = urg, timeout_ms = _ms(timeout), text = text,
	})
	return core_start(pg, proto.MSG_TELL, ipc.wire_bytes_written(&w), push_tell_result)
}

op_start_queue_list :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	sid := u32(field_num(L, 2, "session"))
	if sid == 0 do return {}, "queue_list takes a session"
	fs, fu: u8
	if s := field_str(L, 2, "state"); len(s) > 0 {
		st, ok := proto.queue_state_parse(s)
		if !ok do return {}, "queue_list: invalid state filter"
		fs = u8(st)
	}
	if u := field_str(L, 2, "urgency"); len(u) > 0 {
		urg, ok := proto.queue_urgency_parse(u)
		if !ok do return {}, "queue_list: invalid urgency filter"
		fu = u8(urg)
	}
	b: [16]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_list_req(&w, {session = sid, filter_state = fs, filter_urgency = fu})
	return core_start(pg, proto.MSG_QUEUE_LIST, ipc.wire_bytes_written(&w), push_queue_list)
}

op_start_queue_show :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	sid, seq := u32(field_num(L, 2, "session")), u32(field_num(L, 2, "seq"))
	if sid == 0 || seq == 0 do return {}, "queue_show takes a task id"
	since := u32(field_num(L, 2, "since"))
	b: [16]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_show_req(&w, {session = sid, seq = seq, since_msg = since})
	return core_start(pg, proto.MSG_QUEUE_SHOW, ipc.wire_bytes_written(&w), push_queue_show)
}

op_start_queue_claim :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	sid := u32(field_num(L, 2, "session"))
	if sid == 0 do return {}, "queue_claim takes a session or task"
	seq := u32(field_num(L, 2, "seq"))
	max_n := u32(field_num(L, 2, "max", 1))
	if max_n == 0 || max_n > proto.QUEUE_MAX_CLAIM_MAX do return {}, "queue_claim: max out of range"
	timeout := field_num(L, 2, "timeout")
	if timeout < 0 do return {}, "queue_claim: timeout is ≥ 0"
	no_wait := field_bool(L, 2, "no_wait")
	b: [32]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_claim_req(&w, {
		session = sid, seq = seq, worker_session = pg.opts.session,
		max_count = max_n, timeout_ms = _ms(timeout), no_wait = no_wait,
	})
	op, err := core_start(pg, proto.MSG_QUEUE_CLAIM, ipc.wire_bytes_written(&w), push_queue_claim)
	op.kind, op.session, op.timed_out = .Queue_Claim, sid, push_nil
	return op, err
}

op_start_queue_release :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	sid, seq := u32(field_num(L, 2, "session")), u32(field_num(L, 2, "seq"))
	if sid == 0 || seq == 0 do return {}, "queue_release takes a task id"
	b: [16]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_release_req(&w, {session = sid, seq = seq, worker_session = pg.opts.session})
	return core_start(pg, proto.MSG_QUEUE_RELEASE, ipc.wire_bytes_written(&w), push_true)
}

op_start_queue_wait :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	sid, seq := u32(field_num(L, 2, "session")), u32(field_num(L, 2, "seq"))
	if sid == 0 || seq == 0 do return {}, "queue_wait takes a task id"
	wf := proto.Queue_Wait_For.Done
	if f := field_str(L, 2, "wait_for"); f == "reply" do wf = .Reply
	else if len(f) > 0 && f != "done" do return {}, "queue_wait: for must be done or reply"
	timeout := field_num(L, 2, "timeout")
	if timeout < 0 do return {}, "queue_wait: timeout is ≥ 0"
	since := u32(field_num(L, 2, "since"))
	b: [32]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_wait_req(&w, {session = sid, seq = seq, since_msg = since, timeout_ms = _ms(timeout), wait_for = wf})
	return core_start(pg, proto.MSG_QUEUE_WAIT, ipc.wire_bytes_written(&w), push_queue_wait)
}

op_start_queue_set :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	sid := u32(field_num(L, 2, "session"))
	if sid == 0 do return {}, "queue_set takes a session"
	mc, cap := u32(field_num(L, 2, "max_claim")), u32(field_num(L, 2, "cap"))
	if mc == 0 && cap == 0 do return {}, "queue_set needs max_claim and/or cap"
	b: [16]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_set_req(&w, {session = sid, max_claim = mc, cap = cap})
	return core_start(pg, proto.MSG_QUEUE_SET, ipc.wire_bytes_written(&w), push_true)
}

// ops_cancel drops op i; a waiting queue claim is withdrawn so it steals no task.
ops_cancel :: proc(pg: ^Program, i: int) {
	op := &pg.ops[i]
	#partial switch op.kind {
	case .Queue_Claim:
		b: [8]u8
		w := ipc.wire_writer(b[:])
		proto.enc_queue_unclaim_wait(&w, {session = op.session, req = u32(op.ticket)})
		_send_only(pg, proto.MSG_QUEUE_UNCLAIM_WAIT, ipc.wire_bytes_written(&w))
	case .Adapter:
		adapter_drop(op.adapter)
	}
	ordered_remove(&pg.ops, i)
}

@(private = "file")
_tell_action :: proc(s: string) -> (proto.Queue_Tell_Action, bool) {
	switch s {
	case "create":    return .Create, true
	case "reply":     return .Reply, true
	case "done_ok":   return .Done_Ok, true
	case "done_fail": return .Done_Fail, true
	case "cancel":    return .Cancel, true
	}
	return {}, false
}

@(private = "file")
_send_only :: proc(pg: ^Program, kind: u8, body: []u8) {
	if pg.core_open do _, _ = ipc.client_start(&pg.core, kind, body)
}
