package feature_program

// The native side of p: the one table Lua's kernel holds (native.call,
// native.start, native.cancel). call does something now and returns its
// result; start begins work a fiber waits for and returns its id, and the
// work ends as an Op_Done the loop hands back. Every effect a program has
// passes through here.

import "base:runtime"
import "core:c"
import "core:strings"
import "core:time"
import ipc "../../platform/ipc"
import lua "../../platform/lua"

// Op: native work a fiber waits for, or a stream it reads.
Op :: struct {
	id:       u64,
	kind:     Op_Kind,
	deadline: time.Tick,  // when it ends by itself ({}: never)
	ticket:   ipc.Ticket, // .Core: the request it waits for
	push:     Push_Value, // .Core: how the answer becomes a Lua value
	timed_out: Push_Value, // .Core: a FAIL Timeout is an answer too (nil: an error)
	session:  u32,        // .Lease_Events, .Request_Ends, .Next: whose
	request:  u64,        // .Tell: its request id, once accepted
	orphan:   bool,       // .Tell: its fiber gave up before the id came (cancelled when it does)
	adapter:  ^Adapter,   // .Adapter: its process and control socket (owned)
}

Op_Kind :: enum u8 {
	Timer,        // ends at deadline
	Input,        // the program's stdin is readable (or deadline: nil)
	Core,         // a request to the session core
	Lease_Events, // a stream: what happens to a lease the program holds
	Next,         // a NEXT: the next request to a session (withdrawn when dropped)
	Tell,         // a stream: a TELL's progress notes, then its result (cancelled when dropped)
	Request_Ends, // a stream: requests the program took that ended without its answer
	Adapter,      // a stream: the OPENs of an adapter process (ended with it when dropped)
}

// Push_Value pushes the Lua value payload stands for; false = malformed
// (and nothing pushed).
Push_Value :: #type proc(L: ^lua.State, payload: []u8) -> bool

// Op_Done: how an op ended (more: a stream's next value, it goes on).
// payload and message are owned; push nil = the value is nil.
Op_Done :: struct {
	id:      u64,
	ok:      bool,
	more:    bool,
	payload: []u8,
	push:    Push_Value,
	code:    string, // ok = false: a term error code (failed, timeout, …)
	message: string,
}

// Sync_Op answers with nres values on the stack, or err.
@(private)
Sync_Op :: #type proc(pg: ^Program, L: ^lua.State) -> (nres: c.int, err: string)
// Start_Op checks its argument (stack index 2) and makes the op.
@(private)
Start_Op :: #type proc(pg: ^Program, L: ^lua.State) -> (op: Op, err: string)

@(private = "file")
_SYNC := [?]struct {
	name: string,
	fn:   Sync_Op,
}{
	{"now", op_now}, {"print", op_print}, {"log", op_log}, {"out", op_out}, {"raw", op_raw},
	{"size", op_size}, {"read_file", op_read_file}, {"window", op_window},
	{"screen_load", op_screen_load}, {"admit", op_admit}, {"refuse", op_refuse},
}

@(private = "file")
_START := [?]struct {
	name: string,
	fn:   Start_Op,
}{
	{"timer", op_start_timer}, {"input", op_start_input},
	{"sessions", op_start_sessions}, {"session_open", op_start_session_open}, {"session_kill", op_start_session_kill},
	{"snapshot", op_start_snapshot}, {"settle", op_start_settle}, {"act", op_start_act},
	{"lease", op_start_lease}, {"release", op_start_release}, {"lease_mode", op_start_lease_mode},
	{"lease_events", op_start_lease_events},
	{"tell", op_start_tell}, {"next_request", op_start_next_request},
	{"answer", op_start_answer}, {"progress", op_start_progress}, {"request_ends", op_start_request_ends},
	{"adapter", op_start_adapter},
}

// ops_push_native pushes the native table the kernel is given.
ops_push_native :: proc(L: ^lua.State) {
	lua.createtable(L, 0, 3)
	lua.pushcfunction(L, _native_call)
	lua.setfield(L, -2, "call")
	lua.pushcfunction(L, _native_start)
	lua.setfield(L, -2, "start")
	lua.pushcfunction(L, _native_cancel)
	lua.setfield(L, -2, "cancel")
}

@(private = "file")
_native_call :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	pg, name := program_of(L), lua.tostring(L, 1)
	for s in _SYNC {
		if s.name != name do continue
		nres, err := s.fn(pg, L)
		if len(err) > 0 do return _raise(L, err)
		return nres
	}
	return _raise(L, strings.concatenate({"no native op '", name, "'"}, context.temp_allocator))
}

@(private = "file")
_native_start :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	pg, name := program_of(L), lua.tostring(L, 1)
	for s in _START {
		if s.name != name do continue
		pg.next_op += 1 // a .Core op's request goes out with its id
		op, err := s.fn(pg, L)
		if len(err) > 0 do return _raise(L, err)
		op.id = pg.next_op
		append(&pg.ops, op)
		lua.pushinteger(L, lua.Integer(op.id))
		return 1
	}
	return _raise(L, strings.concatenate({"no native op '", name, "'"}, context.temp_allocator))
}

// _native_cancel drops an op its fiber no longer waits for.
@(private = "file")
_native_cancel :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	pg, id := program_of(L), u64(lua.tointegerx(L, 1, nil))
	for op, i in pg.ops {
		if op.id != id do continue
		ops_cancel(pg, i)
		break
	}
	return 0
}

// ops_finish ends op i (value: what the fiber gets; nil = Lua nil).
ops_finish :: proc(pg: ^Program, i: int, value: Maybe(string) = nil) {
	if s, has := value.?; has {
		ops_finish_with(pg, i, transmute([]u8)s, push_string)
	} else {
		ops_finish_with(pg, i, nil, nil)
	}
}

// ops_finish_with ends op i with payload (copied), pushed by push.
ops_finish_with :: proc(pg: ^Program, i: int, payload: []u8, push: Push_Value) {
	op := pg.ops[i]
	ordered_remove(&pg.ops, i)
	append(&pg.done, Op_Done{id = op.id, ok = true, payload = _clone(payload), push = push})
}

// ops_emit gives stream op i's next value; the stream goes on.
ops_emit :: proc(pg: ^Program, i: int, payload: []u8, push: Push_Value) {
	append(&pg.done, Op_Done{id = pg.ops[i].id, ok = true, more = true, payload = _clone(payload), push = push})
}

push_string :: proc(L: ^lua.State, payload: []u8) -> bool {
	lua.pushstring(L, string(payload))
	return true
}

@(private = "file")
_clone :: proc(b: []u8) -> []u8 {
	if b == nil do return nil
	out := make([]u8, len(b))
	copy(out, b)
	return out
}

// ops_fail ends op i with an error the fiber raises (code: exit code key).
ops_fail :: proc(pg: ^Program, i: int, code, message: string) {
	op := pg.ops[i]
	ordered_remove(&pg.ops, i)
	append(&pg.done, Op_Done{id = op.id, ok = false, code = strings.clone(code), message = strings.clone(message)})
}

// ops_push_done pushes the completions as the kernel's events and forgets them.
ops_push_done :: proc(pg: ^Program, L: ^lua.State) {
	lua.createtable(L, c.int(len(pg.done)), 0)
	for d, i in pg.done {
		_push_event(L, d)
		lua.rawseti(L, -2, lua.Integer(i + 1))
		_done_destroy(d)
	}
	clear(&pg.done)
}

// _push_event: {id, ok, more, value | code, message}. A payload that does
// not decode fails the op (push leaves nothing on the stack then).
@(private = "file")
_push_event :: proc(L: ^lua.State, d: Op_Done) {
	lua.createtable(L, 0, 5)
	lua.pushinteger(L, lua.Integer(d.id))
	lua.setfield(L, -2, "id")
	ok, code, message := d.ok, d.code, d.message
	if ok && d.push != nil {
		if d.push(L, d.payload) {
			lua.setfield(L, -2, "value")
		} else {
			ok, code, message = false, "failed", "the session core sent an answer that does not decode"
		}
	}
	lua.pushboolean(L, 1 if ok else 0)
	lua.setfield(L, -2, "ok")
	if d.more {
		lua.pushboolean(L, 1)
		lua.setfield(L, -2, "more")
	}
	if !ok {
		lua.pushstring(L, code)
		lua.setfield(L, -2, "code")
		lua.pushstring(L, message)
		lua.setfield(L, -2, "message")
	}
}

@(private = "file")
_done_destroy :: proc(d: Op_Done) {
	delete(d.payload)
	delete(d.code)
	delete(d.message)
}

// ops_destroy drops what is still pending (the program ended).
ops_destroy :: proc(pg: ^Program) {
	for op in pg.ops do if op.kind == .Adapter do adapter_drop(op.adapter)
	for d in pg.done do _done_destroy(d)
	delete(pg.done)
	delete(pg.ops)
}

@(private = "file")
_raise :: proc(L: ^lua.State, msg: string) -> c.int {
	lua.pushstring(L, msg)
	return lua.error(L)
}
