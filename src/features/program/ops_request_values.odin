package feature_program

// Lua value pushers for internal per-session queue answers (ops_request.odin).

import proto "../session_proto"
import ipc "../../../packages/ipc"
import lua "../../platform/lua"

push_nil :: proc(L: ^lua.State, payload: []u8) -> bool {
	lua.pushnil(L)
	return true
}

push_tell_result :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	res := proto.dec_queue_tell_res(&r)
	if !ipc.wr_done(&r) do return false
	tid := proto.Queue_Task_Id{res.session, res.seq}
	lua.createtable(L, 0, 8)
	set_str(L, "id", proto.queue_format_task_id(tid))
	set_int(L, "session", int(res.session))
	set_int(L, "seq", int(res.seq))
	set_int(L, "msg_seq", int(res.msg_seq))
	if res.msg_seq > 0 do set_str(L, "msg_id", proto.queue_format_msg_id(tid, res.msg_seq))
	set_str(L, "state", proto.queue_state_name(res.state))
	set_str(L, "urgency", proto.queue_urgency_name(res.urgency))
	set_str(L, "done_result", proto.queue_done_name(res.done_result))
	return true
}

push_queue_list :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	res := proto.dec_queue_list_res(&r, context.temp_allocator)
	if !ipc.wr_done(&r) do return false
	lua.createtable(L, i32(len(res.tasks)), 0)
	for t, i in res.tasks {
		_push_task_summary(L, t)
		lua.rawseti(L, -2, lua.Integer(i + 1))
	}
	return true
}

push_queue_show :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	res := proto.dec_queue_show_res(&r, context.temp_allocator)
	if !ipc.wr_done(&r) do return false
	tid := proto.Queue_Task_Id{res.task.session, res.task.seq}
	_push_task_summary(L, res.task)
	lua.createtable(L, i32(len(res.messages)), 0)
	for m, i in res.messages {
		lua.createtable(L, 0, 4)
		set_str(L, "id", proto.queue_format_msg_id(tid, m.seq))
		set_int(L, "seq", int(m.seq))
		set_int(L, "from", int(m.from))
		set_str(L, "text", m.text)
		lua.rawseti(L, -2, lua.Integer(i + 1))
	}
	lua.setfield(L, -2, "messages")
	return true
}

push_queue_claim :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	res := proto.dec_queue_claim_res(&r, context.temp_allocator)
	if !ipc.wr_done(&r) do return false
	lua.createtable(L, i32(len(res.tasks)), 0)
	for t, i in res.tasks {
		_push_task_summary(L, t)
		lua.rawseti(L, -2, lua.Integer(i + 1))
	}
	return true
}

push_queue_wait :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	res := proto.dec_queue_wait_res(&r)
	if !ipc.wr_done(&r) do return false
	tid := proto.Queue_Task_Id{res.task.session, res.task.seq}
	_push_task_summary(L, res.task)
	set_int(L, "last_msg_seq", int(res.last_msg_seq))
	if res.last_msg_seq > 0 do set_str(L, "last_msg_id", proto.queue_format_msg_id(tid, res.last_msg_seq))
	set_int(L, "last_msg_from", int(res.last_msg_from))
	set_str(L, "last_msg_text", res.last_msg_text)
	return true
}

@(private = "file")
_push_task_summary :: proc(L: ^lua.State, t: proto.Queue_Task_Summary) {
	tid := proto.Queue_Task_Id{t.session, t.seq}
	lua.createtable(L, 0, 12)
	set_str(L, "id", proto.queue_format_task_id(tid))
	set_int(L, "session", int(t.session))
	set_int(L, "seq", int(t.seq))
	set_int(L, "from", int(t.from))
	set_str(L, "state", proto.queue_state_name(t.state))
	set_str(L, "urgency", proto.queue_urgency_name(t.urgency))
	set_str(L, "done_result", proto.queue_done_name(t.done_result))
	set_int(L, "claimer_session", int(t.claimer_session))
	set_str(L, "claimer_principal", t.claimer_principal)
	set_int(L, "msg_count", int(t.msg_count))
	set_str(L, "text", t.text)
}
