package feature_program

// The Lua values request answers become (ops_request.odin).

import "core:fmt"
import "core:strings"
import proto "../session_proto"
import ipc "../../platform/ipc"
import lua "../../platform/lua"

push_nil :: proc(L: ^lua.State, payload: []u8) -> bool {
	lua.pushnil(L)
	return true
}

// push_tell: a tell stream's value: {progress = text} for a note; the result
// {final = true, id, to, status = done|failed|cancelled|timeout|error, text,
// progress} or, rejected, {final = true, reject = empty|too_large|busy|…,
// reason}.
push_tell :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	res := proto.dec_tell_result(&r)
	if !ipc.wr_done(&r) do return false
	lua.createtable(L, 0, 8)
	if res.phase == .Progress {
		set_str(L, "progress", res.progress)
		return true
	}
	set_bool(L, "final", true)
	set_int(L, "id", int(res.id))
	set_int(L, "to", int(res.to))
	if res.phase == .Rejected {
		set_str(L, "reject", _lower(res.reject))
		set_str(L, "reason", _reject_reason(res))
		return true
	}
	set_str(L, "status", _lower(res.status))
	set_str(L, "text", res.text)
	set_str(L, "progress", res.progress)
	return true
}

// push_next_request: {id, from (0 = outside term), parent, body}.
push_next_request :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	m := proto.dec_next_result(&r)
	if !ipc.wr_done(&r) do return false
	lua.createtable(L, 0, 5)
	set_int(L, "id", int(m.id))
	set_int(L, "from", int(m.from))
	set_int(L, "parent", int(m.parent))
	set_str(L, "body", m.body)
	return true
}

// push_request_ended: {id, session, status}.
push_request_ended :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	ev := proto.dec_request_ended(&r)
	if !ipc.wr_done(&r) do return false
	lua.createtable(L, 0, 3)
	set_int(L, "id", int(ev.id))
	set_int(L, "session", int(ev.sid))
	set_str(L, "status", _lower(ev.status))
	return true
}

@(private = "file")
_lower :: proc(v: any) -> string { return strings.to_lower(fmt.tprint(v), context.temp_allocator) }

@(private = "file")
_reject_reason :: proc(res: proto.Tell_Result) -> string {
	switch res.reject {
	case .None, .Busy:   return fmt.tprintf("session %d is busy: its workers are all taken", res.to)
	case .Not_Listening: return fmt.tprintf("session %d takes no requests: no worker waits for one", res.to)
	case .Empty:         return "empty request"
	case .Too_Large:     return fmt.tprintf("request over %d bytes", proto.TELL_BODY_MAX)
	case .Full:          return "too many requests in flight"
	}
	return "rejected"
}
