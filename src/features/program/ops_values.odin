package feature_program

// The Lua values core answers become (Push_Value): each one decodes its
// payload whole before it pushes, so a malformed one pushes nothing.

import "core:fmt"
import "core:strings"
import proto "../session_proto"
import ipc "../../../packages/ipc"
import lua "../../platform/lua"

push_true :: proc(L: ^lua.State, payload: []u8) -> bool {
	lua.pushboolean(L, 1)
	return true
}

push_u32 :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	v := ipc.wr_u32(&r)
	if !r.ok do return false
	lua.pushinteger(L, lua.Integer(v))
	return true
}

// push_rows: the LIST answer as {{id, name, state, process, cwd, title,
// listening, serving, …}}.
push_rows :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	n := int(ipc.wr_u32(&r))
	if !r.ok || n > len(payload) do return false
	rows := make([]proto.Session_Row, n, context.temp_allocator)
	for i in 0 ..< n do rows[i] = proto.dec_row(&r)
	if !r.ok do return false
	lua.createtable(L, i32(n), 0)
	for row, i in rows {
		_push_row(L, row)
		lua.rawseti(L, -2, lua.Integer(i + 1))
	}
	return true
}

@(private = "file")
_push_row :: proc(L: ^lua.State, row: proto.Session_Row) {
	lua.createtable(L, 0, 21)
	set_int(L, "id", int(row.id))
	set_str(L, "name", row.name)
	set_str(L, "state", proto.session_state_name(row.state))
	set_str(L, "source", proto.state_source_name(row.source))
	set_bool(L, "suspect", row.suspect)
	set_bool(L, "active", row.active)
	set_bool(L, "attached", row.attached)
	set_int(L, "pid", int(row.pid))
	set_int(L, "cols", int(row.cols))
	set_int(L, "rows", int(row.rows))
	set_int(L, "exit_code", int(row.exit_code))
	set_int(L, "quiet", int(row.quiet_s))
	set_str(L, "process", row.process)
	set_str(L, "cwd", row.cwd)
	set_str(L, "title", row.title)
	set_str(L, "status", row.status)
	set_str(L, "controller", row.controller)
	set_int(L, "queue_pending", int(row.queue_pending))
	set_int(L, "queue_claimed", int(row.queue_claimed))
	if row.has_cmd_exit do set_int(L, "last_exit", int(row.last_cmd_exit))
	if row.finish_seq > 0 && row.finish_status != .None {
		lua.createtable(L, 0, 3)
		set_int(L, "seq", int(row.finish_seq))
		set_str(L, "status", proto.finish_status_name(row.finish_status))
		if row.has_finish_code do set_int(L, "exit_code", int(row.finish_code))
		lua.setfield(L, -2, "finish")
	}
}

// push_settle: {settled = true, gen, exited, exit_code}.
push_settle :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	res := proto.dec_settle_result(&r)
	if !r.ok do return false
	lua.createtable(L, 0, 4)
	set_bool(L, "settled", true)
	set_int(L, "gen", int(res.gen))
	set_bool(L, "exited", res.exited)
	set_int(L, "exit_code", int(res.exit_code))
	return true
}

// push_act_gen: the screen generation the input went in at.
push_act_gen :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	_ = ipc.wr_u32(&r)
	gen := ipc.wr_u64(&r)
	if !r.ok do return false
	lua.pushinteger(L, lua.Integer(gen))
	return true
}

// push_lease_event: {kind = human|takeover|exited|removed, interrupt (^C or
// Esc), held (bytes held so far), bytes (what was typed), exit_code}.
push_lease_event :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := ipc.wire_reader(payload)
	ev := proto.dec_lease_event(&r)
	if !r.ok do return false
	lua.createtable(L, 0, 5)
	set_str(L, "kind", strings.to_lower(fmt.tprint(ev.kind), context.temp_allocator))
	set_bool(L, "interrupt", ev.interrupt)
	set_int(L, "held", int(ev.held))
	set_str(L, "bytes", ev.bytes)
	set_int(L, "exit_code", int(ev.exit_code))
	return true
}

// push_unsettled: a SETTLE whose timeout passed first.
push_unsettled :: proc(L: ^lua.State, payload: []u8) -> bool {
	lua.createtable(L, 0, 2)
	set_bool(L, "settled", false)
	set_bool(L, "exited", false)
	return true
}
