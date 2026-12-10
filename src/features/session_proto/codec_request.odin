package feature_session_proto

// Wire codecs for internal per-session queue messages (msg_request.odin).

import ipc "../../../packages/ipc"

enc_queue_tell_req :: proc(w: ^ipc.Wire_Writer, m: Queue_Tell_Request) {
	ipc.ww_u32(w, m.session); ipc.ww_u32(w, m.seq); ipc.ww_u32(w, m.from)
	ipc.ww_u8(w, u8(m.action)); ipc.ww_u8(w, u8(m.urgency))
	ipc.ww_u32(w, m.timeout_ms); ipc.ww_str(w, m.text)
}

dec_queue_tell_req :: proc(r: ^ipc.Wire_Reader) -> (m: Queue_Tell_Request) {
	m.session, m.seq, m.from = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u32(r)
	act, urg := ipc.wr_u8(r), ipc.wr_u8(r)
	if act < u8(Queue_Tell_Action.Create) || act > u8(Queue_Tell_Action.Cancel) do r.ok = false
	if urg > u8(Queue_Urgency.Critical) do r.ok = false
	m.action = Queue_Tell_Action(act)
	m.urgency = Queue_Urgency(urg) if urg > 0 else .Normal
	m.timeout_ms, m.text = ipc.wr_u32(r), ipc.wr_str(r)
	return
}

enc_queue_tell_res :: proc(w: ^ipc.Wire_Writer, m: Queue_Tell_Result) {
	ipc.ww_u32(w, m.session); ipc.ww_u32(w, m.seq); ipc.ww_u32(w, m.msg_seq)
	ipc.ww_u8(w, u8(m.state)); ipc.ww_u8(w, u8(m.urgency)); ipc.ww_u8(w, u8(m.done_result))
}

dec_queue_tell_res :: proc(r: ^ipc.Wire_Reader) -> (m: Queue_Tell_Result) {
	m.session, m.seq, m.msg_seq = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u32(r)
	st, urg, dr := ipc.wr_u8(r), ipc.wr_u8(r), ipc.wr_u8(r)
	if !_valid_state(st) || !_valid_urgency(urg) || dr > u8(Queue_Done_Result.Fail) do r.ok = false
	m.state, m.urgency, m.done_result = Queue_State(st), Queue_Urgency(urg), Queue_Done_Result(dr)
	return
}

enc_queue_task_summary :: proc(w: ^ipc.Wire_Writer, m: Queue_Task_Summary) {
	ipc.ww_u32(w, m.session); ipc.ww_u32(w, m.seq); ipc.ww_u32(w, m.from)
	ipc.ww_u8(w, u8(m.state)); ipc.ww_u8(w, u8(m.urgency)); ipc.ww_u8(w, u8(m.done_result))
	ipc.ww_u32(w, m.claimer_session); ipc.ww_str(w, m.claimer_principal)
	ipc.ww_u32(w, m.msg_count); ipc.ww_str(w, m.text)
}

// queue_task_summary_size: the bytes enc_queue_task_summary writes for m.
queue_task_summary_size :: proc(m: Queue_Task_Summary) -> int {
	return 4 + 4 + 4 + 1 + 1 + 1 + 4 + 4 + len(m.claimer_principal) + 4 + 4 + len(m.text)
}

dec_queue_task_summary :: proc(r: ^ipc.Wire_Reader) -> (m: Queue_Task_Summary) {
	m.session, m.seq, m.from = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u32(r)
	st, urg, dr := ipc.wr_u8(r), ipc.wr_u8(r), ipc.wr_u8(r)
	if !_valid_state(st) || !_valid_urgency(urg) || dr > u8(Queue_Done_Result.Fail) do r.ok = false
	m.state, m.urgency, m.done_result = Queue_State(st), Queue_Urgency(urg), Queue_Done_Result(dr)
	m.claimer_session, m.claimer_principal = ipc.wr_u32(r), ipc.wr_str(r)
	m.msg_count, m.text = ipc.wr_u32(r), ipc.wr_str(r)
	return
}

enc_queue_list_req :: proc(w: ^ipc.Wire_Writer, m: Queue_List_Request) {
	ipc.ww_u32(w, m.session); ipc.ww_u8(w, m.filter_state); ipc.ww_u8(w, m.filter_urgency)
}

dec_queue_list_req :: proc(r: ^ipc.Wire_Reader) -> (m: Queue_List_Request) {
	m.session, m.filter_state, m.filter_urgency = ipc.wr_u32(r), ipc.wr_u8(r), ipc.wr_u8(r)
	if m.filter_state != 0 && !_valid_state(m.filter_state) do r.ok = false
	if m.filter_urgency != 0 && !_valid_urgency(m.filter_urgency) do r.ok = false
	return
}

enc_queue_list_res :: proc(w: ^ipc.Wire_Writer, m: Queue_List_Result) {
	ipc.ww_u32(w, m.session); ipc.ww_u32(w, m.cap); ipc.ww_u32(w, m.max_claim)
	ipc.ww_u32(w, u32(len(m.tasks)))
	for t in m.tasks do enc_queue_task_summary(w, t)
}

dec_queue_list_res :: proc(r: ^ipc.Wire_Reader, allocator := context.temp_allocator) -> (m: Queue_List_Result) {
	m.session, m.cap, m.max_claim = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u32(r)
	n := int(ipc.wr_u32(r))
	if !r.ok || n > QUEUE_LIST_MAX {
		r.ok = false
		return
	}
	m.tasks = make([]Queue_Task_Summary, n, allocator)
	for &t in m.tasks do t = dec_queue_task_summary(r)
	return
}

enc_queue_show_req :: proc(w: ^ipc.Wire_Writer, m: Queue_Show_Request) {
	ipc.ww_u32(w, m.session); ipc.ww_u32(w, m.seq); ipc.ww_u32(w, m.since_msg)
}

dec_queue_show_req :: proc(r: ^ipc.Wire_Reader) -> Queue_Show_Request {
	return {ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u32(r)}
}

enc_queue_show_res :: proc(w: ^ipc.Wire_Writer, m: Queue_Show_Result) {
	enc_queue_task_summary(w, m.task)
	ipc.ww_u32(w, u32(len(m.messages)))
	for msg in m.messages {
		ipc.ww_u32(w, msg.seq); ipc.ww_u32(w, msg.from); ipc.ww_str(w, msg.text)
	}
}

dec_queue_show_res :: proc(r: ^ipc.Wire_Reader, allocator := context.temp_allocator) -> (m: Queue_Show_Result) {
	m.task = dec_queue_task_summary(r)
	n := int(ipc.wr_u32(r))
	if !r.ok || n > 4096 {
		r.ok = false
		return
	}
	m.messages = make([]Queue_Message_View, n, allocator)
	for &msg in m.messages {
		msg = {seq = ipc.wr_u32(r), from = ipc.wr_u32(r), text = ipc.wr_str(r)}
	}
	return
}

enc_queue_claim_req :: proc(w: ^ipc.Wire_Writer, m: Queue_Claim_Request) {
	ipc.ww_u32(w, m.session); ipc.ww_u32(w, m.seq); ipc.ww_u32(w, m.worker_session)
	ipc.ww_u32(w, m.max_count); ipc.ww_u32(w, m.timeout_ms); ipc.ww_bool(w, m.no_wait)
}

dec_queue_claim_req :: proc(r: ^ipc.Wire_Reader) -> (m: Queue_Claim_Request) {
	m.session, m.seq, m.worker_session = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u32(r)
	m.max_count, m.timeout_ms, m.no_wait = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_bool(r)
	if m.max_count > QUEUE_MAX_CLAIM_MAX do r.ok = false
	return
}

enc_queue_claim_res :: proc(w: ^ipc.Wire_Writer, m: Queue_Claim_Result) {
	ipc.ww_u32(w, u32(len(m.tasks)))
	for t in m.tasks do enc_queue_task_summary(w, t)
}

dec_queue_claim_res :: proc(r: ^ipc.Wire_Reader, allocator := context.temp_allocator) -> (m: Queue_Claim_Result) {
	n := int(ipc.wr_u32(r))
	if !r.ok || n > QUEUE_MAX_CLAIM_MAX {
		r.ok = false
		return
	}
	m.tasks = make([]Queue_Task_Summary, n, allocator)
	for &t in m.tasks do t = dec_queue_task_summary(r)
	return
}

enc_queue_release_req :: proc(w: ^ipc.Wire_Writer, m: Queue_Release_Request) {
	ipc.ww_u32(w, m.session); ipc.ww_u32(w, m.seq); ipc.ww_u32(w, m.worker_session)
}

dec_queue_release_req :: proc(r: ^ipc.Wire_Reader) -> Queue_Release_Request {
	return {ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u32(r)}
}

enc_queue_wait_req :: proc(w: ^ipc.Wire_Writer, m: Queue_Wait_Request) {
	ipc.ww_u32(w, m.session); ipc.ww_u32(w, m.seq); ipc.ww_u32(w, m.since_msg)
	ipc.ww_u32(w, m.timeout_ms); ipc.ww_u8(w, u8(m.wait_for))
}

dec_queue_wait_req :: proc(r: ^ipc.Wire_Reader) -> (m: Queue_Wait_Request) {
	m.session, m.seq, m.since_msg = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u32(r)
	m.timeout_ms = ipc.wr_u32(r)
	wf := ipc.wr_u8(r)
	if wf < u8(Queue_Wait_For.Done) || wf > u8(Queue_Wait_For.Reply) do r.ok = false
	m.wait_for = Queue_Wait_For(wf)
	return
}

enc_queue_wait_res :: proc(w: ^ipc.Wire_Writer, m: Queue_Wait_Result) {
	enc_queue_task_summary(w, m.task)
	ipc.ww_u32(w, m.last_msg_seq); ipc.ww_u32(w, m.last_msg_from); ipc.ww_str(w, m.last_msg_text)
}

dec_queue_wait_res :: proc(r: ^ipc.Wire_Reader) -> (m: Queue_Wait_Result) {
	m.task = dec_queue_task_summary(r)
	m.last_msg_seq, m.last_msg_from, m.last_msg_text = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_str(r)
	return
}

enc_queue_set_req :: proc(w: ^ipc.Wire_Writer, m: Queue_Set_Request) {
	ipc.ww_u32(w, m.session); ipc.ww_u32(w, m.max_claim); ipc.ww_u32(w, m.cap)
}

dec_queue_set_req :: proc(r: ^ipc.Wire_Reader) -> (m: Queue_Set_Request) {
	m.session, m.max_claim, m.cap = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u32(r)
	if m.max_claim > QUEUE_MAX_CLAIM_MAX || m.cap > QUEUE_CAP_MAX do r.ok = false
	return
}

enc_queue_unclaim_wait :: proc(w: ^ipc.Wire_Writer, m: Queue_Unclaim_Wait_Request) {
	ipc.ww_u32(w, m.session); ipc.ww_u32(w, m.req)
}

dec_queue_unclaim_wait :: proc(r: ^ipc.Wire_Reader) -> Queue_Unclaim_Wait_Request {
	return {ipc.wr_u32(r), ipc.wr_u32(r)}
}

@(private = "file")
_valid_state :: proc(v: u8) -> bool {
	return v >= u8(Queue_State.Pending) && v <= u8(Queue_State.Timeout)
}

@(private = "file")
_valid_urgency :: proc(v: u8) -> bool {
	return v >= u8(Queue_Urgency.Low) && v <= u8(Queue_Urgency.Critical)
}
