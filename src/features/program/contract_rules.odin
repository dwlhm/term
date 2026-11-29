package feature_program

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:strings"
import lua "../../platform/lua"
import proto "../session_proto"

contract_push_table :: proc(L: ^lua.State, c: proto.Contract) {
	lua.createtable(L, 0, 2)
	if len(c.guests) > 0 {
		lua.createtable(L, i32(len(c.guests)), 0)
		for g, i in c.guests {
			lua.pushstring(L, g)
			lua.rawseti(L, -2, lua.Integer(i + 1))
		}
		lua.setfield(L, -2, "guests")
	}
	lua.createtable(L, 0, 6)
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
	_push_sess_entry(L, "message", c.message)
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
	lua.getfield(L, idx, "max")
	if lua.type(L, -1) != .Number && lua.type(L, -1) != .Nil {
		lua.pop(L, 1)
		return "class 'spawn': max must be integer >= 1", false
	}
	if lua.type(L, -1) == .Nil {
		lua.pop(L, 1)
		return "class 'spawn': field 'max' is required (cannot be empty)", false
	}
	max_val := lua.tointegerx(L, -1, nil)
	lua.pop(L, 1)
	if max_val < 1 do return "class 'spawn': max must be integer >= 1", false

	lua.getfield(L, idx, "expiry")
	if lua.type(L, -1) != .String {
		lua.pop(L, 1)
		return "class 'spawn': field 'expiry' is required (cannot be empty)", false
	}
	exp_str := lua.tostring(L, -1)
	exp, eok := proto.parse_expiry(exp_str)
	lua.pop(L, 1)
	if !eok do return fmt.tprintf("class 'spawn': invalid expiry '%s'", exp_str), false

	entry.omitted = false
	entry.rule = {max = {present = true, limit = u32(max_val)}, expiry = exp}
	return "", true
}

@(private)
_parse_sess_rule :: proc(L: ^lua.State, idx: c.int, cls_name: string, entry: ^proto.Entry(proto.Sess_Rule), allocator: runtime.Allocator) -> (string, bool) {
	lua.getfield(L, idx, "sessions")
	if lua.type(L, -1) == .Nil {
		lua.pop(L, 1)
		return fmt.tprintf("class '%s': field 'sessions' is required (cannot be empty)", cls_name), false
	}
	sf, sok := _parse_sessions_field(L, -1, cls_name, allocator)
	lua.pop(L, 1)
	if !sok do return proto.sess_empty(sf) ? fmt.tprintf("class '%s': invalid sessions", cls_name) : "", false

	lua.getfield(L, idx, "expiry")
	if lua.type(L, -1) != .String {
		lua.pop(L, 1)
		return fmt.tprintf("class '%s': field 'expiry' is required (cannot be empty)", cls_name), false
	}
	exp_str := lua.tostring(L, -1)
	exp, eok := proto.parse_expiry(exp_str)
	lua.pop(L, 1)
	if !eok do return fmt.tprintf("class '%s': invalid expiry '%s'", cls_name, exp_str), false

	entry.omitted = false
	entry.rule = {sessions = sf, expiry = exp}
	return "", true
}

@(private = "file")
_parse_sessions_field :: proc(L: ^lua.State, idx: c.int, cls_name: string, allocator: runtime.Allocator) -> (sf: proto.Sessions_Field, ok: bool) {
	if lua.type(L, idx) == .String {
		s := lua.tostring(L, idx)
		if s == "own" do return {own = true}, true
		if s == "any" do return {any = true}, true
		return {}, false
	}
	if lua.type(L, idx) != .Table do return {}, false
	sf.own = _lua_bool_field(L, idx, "own")
	sf.owned_targets, ok = _lua_owned_targets(L, idx, allocator)
	if !ok do return {}, false
	n := int(lua.rawlen(L, idx))
	if n == 0 && !sf.own && len(sf.owned_targets) == 0 do return {}, false
	targets := make([]proto.Session_Target, n, allocator)
	for i in 1 ..= n {
		lua.rawgeti(L, idx, lua.Integer(i))
		t, good := _lua_target(L, allocator)
		if !good do return {}, false
		targets[i - 1] = t
	}
	sf.targets = targets
	return sf, true
}

@(private = "file")
_lua_bool_field :: proc(L: ^lua.State, idx: c.int, key: cstring) -> bool {
	lua.getfield(L, idx, key)
	v := lua.toboolean(L, -1) != 0
	lua.pop(L, 1)
	return v
}

@(private = "file")
_lua_owned_targets :: proc(L: ^lua.State, idx: c.int, allocator: runtime.Allocator) -> (targets: []proto.Session_Target, ok: bool) {
	lua.getfield(L, idx, "owned")
	defer lua.pop(L, 1)
	if lua.type(L, -1) == .Nil do return nil, true
	if lua.type(L, -1) != .Table do return nil, false
	n := int(lua.rawlen(L, -1))
	if n == 0 do return nil, false
	targets = make([]proto.Session_Target, n, allocator)
	for i in 1 ..= n {
		lua.rawgeti(L, -1, lua.Integer(i))
		t, good := _lua_target(L, allocator)
		if !good do return nil, false
		targets[i - 1] = t
	}
	return targets, true
}

@(private = "file")
_lua_target :: proc(L: ^lua.State, allocator: runtime.Allocator) -> (t: proto.Session_Target, ok: bool) {
	#partial switch lua.type(L, -1) {
	case .Number:
		id := lua.tointegerx(L, -1, nil)
		if id <= 0 do break
		defer lua.pop(L, 1)
		return {id = u32(id)}, true
	case .String:
		name := strings.clone(lua.tostring(L, -1), allocator)
		if len(name) == 0 do break
		defer lua.pop(L, 1)
		return {name = name}, true
	}
	lua.pop(L, 1)
	return {}, false
}
