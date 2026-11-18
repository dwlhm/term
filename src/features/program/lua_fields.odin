package feature_program

// Reading the tables a program hands its ops, and building the ones it gets.

import "core:c"
import "core:strings"
import lua "../../platform/lua"

// field_str: t[k] at idx as a string (temp allocator); "" when absent.
field_str :: proc(L: ^lua.State, idx: c.int, k: cstring) -> string {
	lua.getfield(L, idx, k)
	defer lua.pop(L, 1)
	return strings.clone(lua.tostring(L, -1), context.temp_allocator) if lua.type(L, -1) == .String else ""
}

// field_num: t[k] at idx as a number; def when absent or not a number.
field_num :: proc(L: ^lua.State, idx: c.int, k: cstring, def: f64 = 0) -> f64 {
	lua.getfield(L, idx, k)
	defer lua.pop(L, 1)
	return f64(lua.tonumberx(L, -1, nil)) if lua.type(L, -1) == .Number else def
}

field_bool :: proc(L: ^lua.State, idx: c.int, k: cstring) -> bool {
	lua.getfield(L, idx, k)
	defer lua.pop(L, 1)
	return lua.toboolean(L, -1) != 0
}

// field_list: the strings of t[k] (a sequence) at idx (temp allocator).
field_list :: proc(L: ^lua.State, idx: c.int, k: cstring) -> []string {
	lua.getfield(L, idx, k)
	defer lua.pop(L, 1)
	if lua.type(L, -1) != .Table do return nil
	n := int(lua.rawlen(L, -1))
	out := make([]string, n, context.temp_allocator)
	for i in 0 ..< n {
		lua.rawgeti(L, -1, lua.Integer(i + 1))
		out[i] = strings.clone(lua.tostring(L, -1), context.temp_allocator)
		lua.pop(L, 1)
	}
	return out
}

// session_arg: the session id at stack index 2 (a number, or {id = n}).
session_arg :: proc(L: ^lua.State, idx: c.int = 2) -> (u32, bool) {
	v: lua.Integer
	if lua.type(L, idx) == .Table {
		lua.getfield(L, idx, "id")
		v = lua.tointegerx(L, -1, nil)
		lua.pop(L, 1)
	} else {
		v = lua.tointegerx(L, idx, nil)
	}
	if v <= 0 || v > 0xFFFF_FFFF do return 0, false
	return u32(v), true
}

set_str :: proc(L: ^lua.State, k: cstring, v: string) { lua.pushstring(L, v); lua.setfield(L, -2, k) }
set_int :: proc(L: ^lua.State, k: cstring, v: int) { lua.pushinteger(L, lua.Integer(v)); lua.setfield(L, -2, k) }
set_bool :: proc(L: ^lua.State, k: cstring, v: bool) { lua.pushboolean(L, c.int(v)); lua.setfield(L, -2, k) }
