package feature_program

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:strings"
import lua "../../platform/lua"
import proto "../../../packages/session_wire"
contract_push_table :: proc(L: ^lua.State, c: proto.Contract) {
	lua.createtable(L, 0, 1)
	lua.createtable(L, 0, 5)
	if !c.spawn.omitted {
		lua.createtable(L, 0, 2)
		lua.pushinteger(L, lua.Integer(c.spawn.rule.max.limit))
		lua.setfield(L, -2, "max")
		lua.pushstring(L, proto.format_expiry(c.spawn.rule.expiry))
		lua.setfield(L, -2, "expiry")
		lua.setfield(L, -2, "spawn")
	}
	_push_sess_entry(L, "observe", c.observe)
	_push_sess_entry(L, "act", c.act)
	_push_sess_entry(L, "kill", c.kill)
	_push_sess_entry(L, "shape", c.shape)
	lua.setfield(L, -2, "allow")
}

@(private = "file")
_push_sess_entry :: proc(L: ^lua.State, name: string, entry: proto.Entry(proto.Sess_Rule)) {
	if entry.omitted do return
	lua.createtable(L, 0, 2)
	_push_sessions(L, entry.rule.sessions)
	lua.setfield(L, -2, "sessions")
	lua.pushstring(L, proto.format_expiry(entry.rule.expiry))
	lua.setfield(L, -2, "expiry")
	c_name := strings.clone_to_cstring(name, context.temp_allocator)
	lua.setfield(L, -2, c_name)
}

@(private = "file")
_push_sessions :: proc(L: ^lua.State, s: proto.Sessions_Field) {
	if s.any || (!s.own && len(s.targets) == 0 && len(s.owned_targets) == 0) {
		lua.pushstring(L, "any" if s.any else "")
		return
	}
	if s.own && len(s.targets) == 0 && len(s.owned_targets) == 0 {
		lua.pushstring(L, "own")
		return
	}
	lua.createtable(L, i32(len(s.targets)), 2)
	if s.own {
		lua.pushboolean(L, 1)
		lua.setfield(L, -2, "own")
	}
	for t, i in s.targets do _push_target(L, t, lua.Integer(i + 1))
	if len(s.owned_targets) > 0 {
		lua.createtable(L, i32(len(s.owned_targets)), 0)
		for t, i in s.owned_targets do _push_target(L, t, lua.Integer(i + 1))
		lua.setfield(L, -2, "owned")
	}
}

@(private = "file")
_push_target :: proc(L: ^lua.State, t: proto.Session_Target, at: lua.Integer) {
	if t.id > 0 do lua.pushinteger(L, lua.Integer(t.id))
	else do lua.pushstring(L, t.name)
	lua.rawseti(L, -2, at)
}

@(private)
_table_count :: proc(L: ^lua.State, idx: c.int) -> int {
	top := lua.gettop(L)
	actual_idx := idx if idx > 0 else (top + idx + 1)
	count := 0
	lua.pushnil(L)
	for lua.next(L, actual_idx) != 0 {
		count += 1
		lua.pop(L, 1)
	}
	return count
}

@(private)
_parse_spawn :: proc(L: ^lua.State, idx: c.int, entry: ^proto.Entry(proto.Spawn_Rule)) -> (string, bool) {
	abs := lua.absindex(L, idx)
	lua.pushnil(L)
	for lua.next(L, abs) != 0 {
		if lua.type(L, -2) != .String {
			lua.pop(L, 2)
			return "class 'spawn': keys must be strings", false
		}
		k := lua.tostring(L, -2)
		if k != "max" && k != "expiry" {
			err := fmt.tprintf("class 'spawn': unknown field '%s'", k)
			lua.pop(L, 2)
			return err, false
		}
		lua.pop(L, 1)
	}

	_rawgetfield(L, abs, "max")
	if lua.type(L, -1) == .Nil {
		lua.pop(L, 1)
		return "class 'spawn': field 'max' is required (cannot be empty)", false
	}
	if lua.type(L, -1) != .Number || lua.isinteger(L, -1) == 0 {
		lua.pop(L, 1)
		return "class 'spawn': max must be integer >= 1", false
	}
	max_val := lua.tointegerx(L, -1, nil)
	lua.pop(L, 1)
	if max_val < 1 || max_val > i64(max(u32)) do return "class 'spawn': max must be integer >= 1", false

	_rawgetfield(L, abs, "expiry")
	if lua.type(L, -1) != .String {
		lua.pop(L, 1)
		return "class 'spawn': field 'expiry' is required (cannot be empty)", false
	}
	exp_str := lua.tostring(L, -1)
	exp, eok := proto.parse_expiry(exp_str)
	if !eok {
		err := fmt.tprintf("class 'spawn': invalid expiry '%s'", exp_str)
		lua.pop(L, 1)
		return err, false
	}
	lua.pop(L, 1)

	entry.omitted = false
	entry.rule = {max = {present = true, limit = u32(max_val)}, expiry = exp}
	return "", true
}

@(private)
_parse_sess_rule :: proc(L: ^lua.State, idx: c.int, cls_name: string, entry: ^proto.Entry(proto.Sess_Rule), allocator: runtime.Allocator) -> (string, bool) {
	abs := lua.absindex(L, idx)
	lua.pushnil(L)
	for lua.next(L, abs) != 0 {
		if lua.type(L, -2) != .String {
			lua.pop(L, 2)
			return fmt.tprintf("class '%s': keys must be strings", cls_name), false
		}
		k := lua.tostring(L, -2)
		if k != "sessions" && k != "expiry" {
			err := fmt.tprintf("class '%s': unknown field '%s'", cls_name, k)
			lua.pop(L, 2)
			return err, false
		}
		lua.pop(L, 1)
	}

	_rawgetfield(L, abs, "sessions")
	if lua.type(L, -1) == .Nil {
		lua.pop(L, 1)
		return fmt.tprintf("class '%s': field 'sessions' is required (cannot be empty)", cls_name), false
	}
	sf, sok := _parse_sessions_field(L, -1, allocator)
	lua.pop(L, 1)
	if !sok do return fmt.tprintf("class '%s': invalid sessions", cls_name), false

	_rawgetfield(L, abs, "expiry")
	if lua.type(L, -1) != .String {
		lua.pop(L, 1)
		return fmt.tprintf("class '%s': field 'expiry' is required (cannot be empty)", cls_name), false
	}
	exp_str := lua.tostring(L, -1)
	exp, eok := proto.parse_expiry(exp_str)
	if !eok {
		err := fmt.tprintf("class '%s': invalid expiry '%s'", cls_name, exp_str)
		lua.pop(L, 1)
		return err, false
	}
	lua.pop(L, 1)

	entry.omitted = false
	entry.rule = {sessions = sf, expiry = exp}
	return "", true
}

@(private = "file")
_parse_sessions_field :: proc(L: ^lua.State, idx: c.int, allocator: runtime.Allocator) -> (sf: proto.Sessions_Field, ok: bool) {
	abs := lua.absindex(L, idx)
	if lua.type(L, abs) == .String {
		s := lua.tostring(L, abs)
		if s == "own" do return {own = true}, true
		if s == "any" do return {any = true}, true
		return {}, false
	}
	if lua.type(L, abs) != .Table do return {}, false
	n := int(lua.rawlen(L, abs))
	// Reject unknown string keys and sparse/out-of-range numeric indices.
	lua.pushnil(L)
	for lua.next(L, abs) != 0 {
		kt := lua.type(L, -2)
		if kt == .String {
			k := lua.tostring(L, -2)
			if k != "own" && k != "owned" {
				lua.pop(L, 2)
				return {}, false
			}
		} else if kt == .Number && lua.isinteger(L, -2) != 0 {
			i := lua.tointegerx(L, -2, nil)
			if i < 1 || i > i64(n) {
				lua.pop(L, 2)
				return {}, false
			}
		} else {
			lua.pop(L, 2)
			return {}, false
		}
		lua.pop(L, 1)
	}
	own_val, own_ok := _lua_bool_field(L, abs, "own")
	if !own_ok do return {}, false
	sf.own = own_val
	sf.owned_targets, ok = _lua_owned_targets(L, abs, allocator)
	if !ok do return {}, false
	if n == 0 && !sf.own && len(sf.owned_targets) == 0 do return {}, false
	targets := make([]proto.Session_Target, n, allocator)
	for i in 1 ..= n {
		lua.rawgeti(L, abs, lua.Integer(i))
		t, good := _lua_target(L, allocator)
		if !good do return {}, false
		targets[i - 1] = t
	}
	sf.targets = targets
	return sf, true
}

@(private = "file")
_lua_bool_field :: proc(L: ^lua.State, idx: c.int, key: string) -> (val: bool, ok: bool) {
	_rawgetfield(L, idx, key)
	defer lua.pop(L, 1)
	t := lua.type(L, -1)
	if t == .Nil do return false, true
	if t != .Boolean do return false, false
	return lua.toboolean(L, -1) != 0, true
}

@(private = "file")
_lua_owned_targets :: proc(L: ^lua.State, idx: c.int, allocator: runtime.Allocator) -> (targets: []proto.Session_Target, ok: bool) {
	_rawgetfield(L, idx, "owned")
	defer lua.pop(L, 1)
	if lua.type(L, -1) == .Nil do return nil, true
	if lua.type(L, -1) != .Table do return nil, false
	arr_idx := lua.gettop(L)
	n := int(lua.rawlen(L, arr_idx))
	if n == 0 do return nil, false
	// Reject non-contiguous or non-integer keys in `owned`.
	lua.pushnil(L)
	for lua.next(L, arr_idx) != 0 {
		if lua.type(L, -2) != .Number || lua.isinteger(L, -2) == 0 {
			lua.pop(L, 2)
			return nil, false
		}
		i := lua.tointegerx(L, -2, nil)
		if i < 1 || i > i64(n) {
			lua.pop(L, 2)
			return nil, false
		}
		lua.pop(L, 1)
	}
	targets = make([]proto.Session_Target, n, allocator)
	for i in 1 ..= n {
		lua.rawgeti(L, arr_idx, lua.Integer(i))
		t, good := _lua_target(L, allocator)
		if !good do return nil, false
		targets[i - 1] = t
	}
	return targets, true
}

@(private = "file")
_lua_target :: proc(L: ^lua.State, allocator: runtime.Allocator) -> (t: proto.Session_Target, ok: bool) {
	defer lua.pop(L, 1)
	#partial switch lua.type(L, -1) {
	case .Number:
		if lua.isinteger(L, -1) == 0 do return {}, false
		id := lua.tointegerx(L, -1, nil)
		if id < 1 || id > i64(max(u32)) do return {}, false
		return {id = u32(id)}, true
	case .String:
		s := lua.tostring(L, -1)
		if len(s) == 0 do return {}, false
		return {name = strings.clone(s, allocator)}, true
	}
	return {}, false
}
