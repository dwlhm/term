package feature_session_proto

// Formatting and parsing helpers for hierarchical queue identifiers:
//   session id = 54 · task id = 54#7 · thread message id = 54#7.3
// and enum text representations.

import "core:fmt"
import "core:strconv"
import "core:strings"

queue_urgency_name :: proc(u: Queue_Urgency) -> string {
	switch u {
	case .Low:      return "low"
	case .Normal:   return "normal"
	case .High:     return "high"
	case .Critical: return "critical"
	}
	return "normal"
}

queue_urgency_parse :: proc(s: string) -> (Queue_Urgency, bool) {
	switch s {
	case "low":      return .Low, true
	case "normal":   return .Normal, true
	case "high":     return .High, true
	case "critical": return .Critical, true
	}
	return {}, false
}

queue_state_name :: proc(st: Queue_State) -> string {
	switch st {
	case .Pending:   return "pending"
	case .Claimed:   return "claimed"
	case .Done:      return "done"
	case .Cancelled: return "cancelled"
	case .Timeout:   return "timeout"
	}
	return "unknown"
}

queue_state_parse :: proc(s: string) -> (Queue_State, bool) {
	switch s {
	case "pending":   return .Pending, true
	case "claimed":   return .Claimed, true
	case "done":      return .Done, true
	case "cancelled": return .Cancelled, true
	case "timeout":   return .Timeout, true
	}
	return {}, false
}

queue_done_name :: proc(d: Queue_Done_Result) -> string {
	switch d {
	case .None: return ""
	case .Ok:   return "ok"
	case .Fail: return "fail"
	}
	return ""
}

queue_parse_task_id :: proc(s: string) -> (id: Queue_Task_Id, ok: bool) {
	hash := strings.index_byte(s, '#')
	if hash <= 0 || hash + 1 >= len(s) do return {}, false
	sess, ok1 := _parse_pos_u32(s[:hash])
	seq, ok2 := _parse_pos_u32(s[hash + 1:])
	if !ok1 || !ok2 do return {}, false
	return {session = sess, seq = seq}, true
}

queue_parse_msg_id :: proc(s: string) -> (id: Queue_Task_Id, msg_seq: u32, has_task: bool, ok: bool) {
	dot := strings.index_byte(s, '.')
	if dot < 0 {
		m, mok := _parse_pos_u32(s)
		return {}, m, false, mok
	}
	tid, tok := queue_parse_task_id(s[:dot])
	m, mok := _parse_pos_u32(s[dot + 1:])
	if !tok || !mok do return {}, 0, false, false
	return tid, m, true, true
}

queue_format_task_id :: proc(id: Queue_Task_Id, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("%d#%d", id.session, id.seq, allocator = allocator)
}

queue_format_msg_id :: proc(id: Queue_Task_Id, msg_seq: u32, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("%d#%d.%d", id.session, id.seq, msg_seq, allocator = allocator)
}

@(private = "file")
_parse_pos_u32 :: proc(s: string) -> (u32, bool) {
	v, ok := strconv.parse_uint(s, 10)
	return u32(v), ok && v > 0 && v <= uint(max(u32))
}
