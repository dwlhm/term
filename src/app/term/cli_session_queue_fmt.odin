package term

// Text and JSON formatters for `termctl tell` and `termctl queue`.

import "core:encoding/json"
import "core:fmt"
import proto "../../features/session_proto"

Tell_Out_Json :: struct {
	id:          string,
	session:     u32,
	seq:         u32,
	msg_id:      string,
	msg_seq:     u32,
	state:       string,
	urgency:     string,
	done_result: string,
}

Queue_Task_Json :: struct {
	id:                string,
	session:           u32,
	seq:               u32,
	from:              u32,
	state:             string,
	urgency:           string,
	done_result:       string,
	claimer_session:   u32,
	claimer_principal: string,
	messages:          u32,
	text:              string,
}

Queue_Msg_Json :: struct {
	id:   string,
	seq:  u32,
	from: u32,
	text: string,
}

Queue_Show_Json :: struct {
	using task: Queue_Task_Json,
	thread:     []Queue_Msg_Json,
}

Queue_Wait_Json :: struct {
	using task:    Queue_Task_Json,
	last_msg_id:   string,
	last_msg_seq:  u32,
	last_msg_from: u32,
	last_msg_text: string,
}

_task_json :: proc(t: proto.Queue_Task_Summary) -> Queue_Task_Json {
	tid := proto.Queue_Task_Id{t.session, t.seq}
	return {
		id                = proto.queue_format_task_id(tid),
		session           = t.session,
		seq               = t.seq,
		from              = t.from,
		state             = proto.queue_state_name(t.state),
		urgency           = proto.queue_urgency_name(t.urgency),
		done_result       = proto.queue_done_name(t.done_result),
		claimer_session   = t.claimer_session,
		claimer_principal = t.claimer_principal,
		messages          = t.msg_count,
		text              = t.text,
	}
}

_print_tell_res :: proc(res: proto.Queue_Tell_Result, action: proto.Queue_Tell_Action, as_json: bool) {
	tid := proto.Queue_Task_Id{res.session, res.seq}
	id_str := proto.queue_format_task_id(tid)
	msg_str := proto.queue_format_msg_id(tid, res.msg_seq) if res.msg_seq > 0 else ""
	if as_json {
		out := Tell_Out_Json{
			id = id_str, session = res.session, seq = res.seq,
			msg_id = msg_str, msg_seq = res.msg_seq,
			state = proto.queue_state_name(res.state),
			urgency = proto.queue_urgency_name(res.urgency),
			done_result = proto.queue_done_name(res.done_result),
		}
		_emit_json(out)
		return
	}
	if action == .Reply && len(msg_str) > 0 do fmt.println(msg_str)
	else do fmt.println(id_str)
}

_print_queue_list :: proc(res: proto.Queue_List_Result, as_json: bool) {
	if as_json {
		rows := make([]Queue_Task_Json, len(res.tasks), context.temp_allocator)
		for t, i in res.tasks do rows[i] = _task_json(t)
		_emit_json(rows)
		return
	}
	if len(res.tasks) == 0 {
		fmt.printfln("queue %d: empty (cap=%d, max-claim=%d)", res.session, res.cap, res.max_claim)
		return
	}
	for t in res.tasks {
		id := proto.queue_format_task_id({t.session, t.seq})
		cl := _claimer_label(t)
		fmt.printfln("%s\t%s\t%s\t%s\t%d\t%s", id, proto.queue_state_name(t.state), proto.queue_urgency_name(t.urgency), cl, t.msg_count, _cli_clean(t.text))
	}
}

_print_queue_show :: proc(res: proto.Queue_Show_Result, as_json: bool) {
	tid := proto.Queue_Task_Id{res.task.session, res.task.seq}
	if as_json {
		msgs := make([]Queue_Msg_Json, len(res.messages), context.temp_allocator)
		for m, i in res.messages {
			msgs[i] = {id = proto.queue_format_msg_id(tid, m.seq), seq = m.seq, from = m.from, text = m.text}
		}
		_emit_json(Queue_Show_Json{task = _task_json(res.task), thread = msgs})
		return
	}
	st := proto.queue_state_name(res.task.state)
	if res.task.state == .Done do st = fmt.tprintf("done(%s)", proto.queue_done_name(res.task.done_result))
	fmt.printfln("%s  state=%s  urgency=%s  claimer=%s", proto.queue_format_task_id(tid), st, proto.queue_urgency_name(res.task.urgency), _claimer_label(res.task))
	for m in res.messages {
		who := fmt.tprintf("session %d", m.from) if m.from != 0 else "external"
		fmt.printfln("  %s [%s] %s", proto.queue_format_msg_id(tid, m.seq), who, m.text)
	}
}

_print_queue_claim :: proc(tasks: []proto.Queue_Task_Summary, multi, as_json: bool) {
	if as_json {
		if !multi && len(tasks) == 1 {
			_emit_json(_task_json(tasks[0]))
			return
		}
		rows := make([]Queue_Task_Json, len(tasks), context.temp_allocator)
		for t, i in tasks do rows[i] = _task_json(t)
		_emit_json(rows)
		return
	}
	for t in tasks {
		id := proto.queue_format_task_id({t.session, t.seq})
		fmt.printfln("%s\t%s\t%s", id, proto.queue_urgency_name(t.urgency), _cli_clean(t.text))
	}
}

_print_queue_release :: proc(tid: proto.Queue_Task_Id, as_json: bool) {
	id := proto.queue_format_task_id(tid)
	if as_json do _emit_json(struct { id: string, released: bool }{id, true})
	else do fmt.println(id)
}

_print_queue_wait :: proc(res: proto.Queue_Wait_Result, as_json: bool) {
	tid := proto.Queue_Task_Id{res.task.session, res.task.seq}
	msg_id := proto.queue_format_msg_id(tid, res.last_msg_seq) if res.last_msg_seq > 0 else ""
	if as_json {
		_emit_json(Queue_Wait_Json{
			task = _task_json(res.task), last_msg_id = msg_id,
			last_msg_seq = res.last_msg_seq, last_msg_from = res.last_msg_from, last_msg_text = res.last_msg_text,
		})
		return
	}
	st := proto.queue_state_name(res.task.state)
	if res.task.state == .Done do st = fmt.tprintf("done:%s", proto.queue_done_name(res.task.done_result))
	fmt.printfln("%s\t%s\t%s\t%s", proto.queue_format_task_id(tid), st, msg_id, _cli_clean(res.last_msg_text))
}

_print_queue_set :: proc(sid, max_claim, cap: u32, as_json: bool) {
	if as_json {
		_emit_json(struct { session, max_claim, cap: u32 }{sid, max_claim, cap})
		return
	}
	fmt.printfln("queue %d updated", sid)
}

@(private = "file")
_claimer_label :: proc(t: proto.Queue_Task_Summary) -> string {
	if t.state != .Claimed do return "-"
	if t.claimer_session != 0 do return fmt.tprintf("session:%d", t.claimer_session)
	return t.claimer_principal if len(t.claimer_principal) > 0 else "-"
}

@(private = "file")
_emit_json :: proc(v: any) {
	data, err := json.marshal(v, {}, context.temp_allocator)
	fmt.println(string(data) if err == nil else "{}")
}
