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
import lua "../../platform/lua"

// Op: native work a fiber waits for.
Op :: struct {
	id:       u64,
	kind:     Op_Kind,
	deadline: time.Tick, // when it ends by itself ({}: never)
}

Op_Kind :: enum u8 {
	Timer, // ends at deadline
	Input, // the program's stdin is readable (or deadline: nil)
}

// Op_Done: how an op ended; value and message are owned.
Op_Done :: struct {
	id:      u64,
	ok:      bool,
	value:   Maybe(string),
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
}

@(private = "file")
_START := [?]struct {
	name: string,
	fn:   Start_Op,
}{
	{"timer", op_start_timer}, {"input", op_start_input},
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
		op, err := s.fn(pg, L)
		if len(err) > 0 do return _raise(L, err)
		pg.next_op += 1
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
		ordered_remove(&pg.ops, i)
		break
	}
	return 0
}

// ops_finish ends op i (value: what the fiber gets; nil = Lua nil).
ops_finish :: proc(pg: ^Program, i: int, value: Maybe(string) = nil) {
	op := pg.ops[i]
	ordered_remove(&pg.ops, i)
	v: Maybe(string)
	if s, has := value.?; has do v = strings.clone(s)
	append(&pg.done, Op_Done{id = op.id, ok = true, value = v})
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
		lua.createtable(L, 0, 4)
		lua.pushinteger(L, lua.Integer(d.id))
		lua.setfield(L, -2, "id")
		lua.pushboolean(L, 1 if d.ok else 0)
		lua.setfield(L, -2, "ok")
		if s, has := d.value.?; has {
			lua.pushstring(L, s)
			lua.setfield(L, -2, "value")
		}
		if !d.ok {
			lua.pushstring(L, d.code)
			lua.setfield(L, -2, "code")
			lua.pushstring(L, d.message)
			lua.setfield(L, -2, "message")
		}
		lua.rawseti(L, -2, lua.Integer(i + 1))
		_done_destroy(d)
	}
	clear(&pg.done)
}

@(private = "file")
_done_destroy :: proc(d: Op_Done) {
	if s, has := d.value.?; has do delete(s)
	delete(d.code)
	delete(d.message)
}

// ops_destroy drops what is still pending (the program ended).
ops_destroy :: proc(pg: ^Program) {
	for d in pg.done do _done_destroy(d)
	delete(pg.done)
	delete(pg.ops)
}

@(private = "file")
_raise :: proc(L: ^lua.State, msg: string) -> c.int {
	lua.pushstring(L, msg)
	return lua.error(L)
}
