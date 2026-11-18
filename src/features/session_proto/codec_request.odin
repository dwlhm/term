package feature_session_proto

// Codecs of request payloads (msg_request.odin).

import ipc "../../platform/ipc"

enc_tell_req :: proc(w: ^ipc.Wire_Writer, m: Tell_Request) {
	ipc.ww_u32(w, m.to); ipc.ww_u32(w, m.from); ipc.ww_u32(w, m.timeout_ms); ipc.ww_u64(w, m.parent); ipc.ww_bool(w, m.wait)
	ipc.ww_str(w, m.body)
}

dec_tell_req :: proc(r: ^ipc.Wire_Reader) -> (m: Tell_Request) {
	m.to, m.from, m.timeout_ms, m.parent, m.wait = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_u64(r), ipc.wr_bool(r)
	m.body = ipc.wr_str(r)
	return
}

enc_tell_result :: proc(w: ^ipc.Wire_Writer, m: Tell_Result) {
	ipc.ww_u64(w, m.id)
	ipc.ww_u8(w, u8(m.phase)); ipc.ww_u8(w, u8(m.reject)); ipc.ww_u8(w, u8(m.status))
	ipc.ww_u32(w, m.from); ipc.ww_u32(w, m.to)
	ipc.ww_str(w, m.progress); ipc.ww_str(w, m.text)
}

dec_tell_result :: proc(r: ^ipc.Wire_Reader) -> (m: Tell_Result) {
	m.id = ipc.wr_u64(r)
	phase, reject, status := ipc.wr_u8(r), ipc.wr_u8(r), ipc.wr_u8(r)
	if phase < u8(Tell_Phase.Accepted) || phase > u8(Tell_Phase.Finished) do r.ok = false
	if reject > u8(max(Tell_Reject)) || status > u8(max(Tell_Status)) do r.ok = false
	m.phase, m.reject, m.status = Tell_Phase(phase), Tell_Reject(reject), Tell_Status(status)
	m.from, m.to = ipc.wr_u32(r), ipc.wr_u32(r)
	m.progress, m.text = ipc.wr_str(r), ipc.wr_str(r)
	return
}

enc_next_req :: proc(w: ^ipc.Wire_Writer, m: Next_Request) {
	ipc.ww_u32(w, m.sid); ipc.ww_u32(w, m.timeout_ms); ipc.ww_bool(w, m.hold)
}

dec_next_req :: proc(r: ^ipc.Wire_Reader) -> (m: Next_Request) {
	m.sid, m.timeout_ms, m.hold = ipc.wr_u32(r), ipc.wr_u32(r), ipc.wr_bool(r)
	return
}

enc_unlisten :: proc(w: ^ipc.Wire_Writer, m: Unlisten_Request) { ipc.ww_u32(w, m.sid); ipc.ww_u32(w, m.req) }
dec_unlisten :: proc(r: ^ipc.Wire_Reader) -> Unlisten_Request { return {ipc.wr_u32(r), ipc.wr_u32(r)} }

enc_next_result :: proc(w: ^ipc.Wire_Writer, m: Next_Result) {
	ipc.ww_u64(w, m.id); ipc.ww_u32(w, m.from); ipc.ww_u64(w, m.parent); ipc.ww_str(w, m.body)
}

dec_next_result :: proc(r: ^ipc.Wire_Reader) -> (m: Next_Result) {
	m.id, m.from, m.parent, m.body = ipc.wr_u64(r), ipc.wr_u32(r), ipc.wr_u64(r), ipc.wr_str(r)
	return
}

enc_answer :: proc(w: ^ipc.Wire_Writer, m: Answer_Msg) {
	ipc.ww_u32(w, m.sid); ipc.ww_u64(w, m.id); ipc.ww_bool(w, m.failed); ipc.ww_str(w, m.text)
}

dec_answer :: proc(r: ^ipc.Wire_Reader) -> (m: Answer_Msg) {
	m.sid, m.id, m.failed, m.text = ipc.wr_u32(r), ipc.wr_u64(r), ipc.wr_bool(r), ipc.wr_str(r)
	return
}

enc_result_req :: proc(w: ^ipc.Wire_Writer, m: Result_Request) {
	ipc.ww_bool(w, m.wait); ipc.ww_bool(w, m.follow); ipc.ww_u32(w, m.timeout_ms)
	ipc.ww_u32(w, m.n_ids)
	ids := m.ids
	for id in ids[:min(m.n_ids, RESULT_MAX_IDS)] do ipc.ww_u64(w, id)
}

dec_result_req :: proc(r: ^ipc.Wire_Reader) -> (m: Result_Request) {
	m.wait, m.follow, m.timeout_ms = ipc.wr_bool(r), ipc.wr_bool(r), ipc.wr_u32(r)
	m.n_ids = ipc.wr_u32(r)
	if m.n_ids == 0 || m.n_ids > RESULT_MAX_IDS {
		r.ok = false
		return
	}
	n := m.n_ids
	for k in 0 ..< n do m.ids[k] = ipc.wr_u64(r)
	return
}

enc_request_ended :: proc(w: ^ipc.Wire_Writer, m: Request_Ended) {
	ipc.ww_u32(w, m.sid); ipc.ww_u64(w, m.id); ipc.ww_u8(w, u8(m.status))
}

dec_request_ended :: proc(r: ^ipc.Wire_Reader) -> (m: Request_Ended) {
	m.sid, m.id = ipc.wr_u32(r), ipc.wr_u64(r)
	status := ipc.wr_u8(r)
	if status > u8(max(Tell_Status)) do r.ok = false
	m.status = Tell_Status(status)
	return
}
