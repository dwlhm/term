package feature_program

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import lua "../../platform/lua"
import proto "../session_proto"

Contract_Validation_Result :: struct {
	contract: proto.Contract,
	warnings: [dynamic]string,
	err:      string,
	ok:       bool,
}

contract_load :: proc(path: string, allocator := context.temp_allocator) -> Contract_Validation_Result {
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil {
		return {err = fmt.tprintf("%s: %s", path, os.error_string(rerr))}
	}
	return contract_eval(string(data), strings.concatenate({"@", path}, allocator), allocator)
}

contract_eval :: proc(source: string, name: string = "@contract", allocator := context.temp_allocator) -> Contract_Validation_Result {
	vm, vok := vm_open(budget = 2 * time.Second, mem_cap = 16 * 1024 * 1024)
	if !vok do return {err = "cannot start Lua sandbox"}
	defer vm_close(vm)
	L := vm.L

	_contract_install_runtime(L)
	if err, ok := vm_load(vm, source, name); !ok do return {err = err}
	if err, ok := vm_call(vm, 0, 1); !ok do return {err = err}
	return _contract_validate_stack(L, allocator)
}

@(private = "file")
_contract_install_runtime :: proc(L: ^lua.State) {
	lua.createtable(L, 0, 1)
	lua.pushcfunction(L, _contract_constructor)
	lua.setfield(L, -2, "contract")
	lua.setglobal(L, "term")

	lua.pushcfunction(L, _contract_require)
	lua.setglobal(L, "require")
}

@(private = "file")
_contract_constructor :: proc "c" (L: ^lua.State) -> c.int {
	if lua.type(L, 1) != .Table {
		lua.pushstring(L, "term.contract takes a table")
		return lua.error(L)
	}
	lua.createtable(L, 0, 1)
	lua.pushstring(L, "term.contract")
	lua.setfield(L, -2, "__name")
	lua.setmetatable(L, 1)
	lua.settop(L, 1)
	return 1
}

@(private = "file")
_contract_require :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	mod := lua.tostring(L, 1)
	if mod != "term" && !strings.has_prefix(mod, "term.") {
		msg := strings.clone_to_cstring(fmt.tprintf("cannot require '%s' in contract: only term allowed", mod), context.temp_allocator)
		lua.pushstring(L, string(msg))
		return lua.error(L)
	}
	lua.createtable(L, 0, 0)
	return 1
}

@(private = "file")
_contract_validate_stack :: proc(L: ^lua.State, allocator: runtime.Allocator) -> (res: Contract_Validation_Result) {
	res.warnings = make([dynamic]string, allocator)
	if lua.type(L, -1) != .Table do return {err = "does not return a table"}
	if lua.getmetatable(L, -1) == 0 do return {err = "does not return term.contract{…}"}
	lua.getfield(L, -1, "__name")
	name := lua.tostring(L, -1)
	lua.pop(L, 2)
	if name != "term.contract" do return {err = "does not return term.contract{…}"}

	if perr, pok := _check_pure_data(L, -1, 0); !pok do return {err = perr}
	if gerr, gok := _parse_guests(L, -1, &res.contract, allocator); !gok do return {err = gerr}
	if aerr, aok := _parse_allow(L, -1, &res, allocator); !aok do return {err = aerr}
	res.ok = true
	return res
}

@(private = "file")
_check_pure_data :: proc(L: ^lua.State, idx: c.int, depth: int) -> (string, bool) {
	if depth > 10 do return "contract nesting too deep", false
	top := lua.gettop(L)
	actual_idx := idx if idx > 0 else (top + idx + 1)
	lua.pushnil(L)
	for lua.next(L, actual_idx) != 0 {
		kt := lua.type(L, -2)
		vt := lua.type(L, -1)
		if kt != .String && kt != .Number {
			lua.pop(L, 2)
			return "contract table keys must be strings or numbers", false
		}
		if vt == .Function || kt == .Function {
			lua.pop(L, 2)
			return "contract must be pure data: functions are not allowed", false
		}
		if vt == .Thread || vt == .Userdata || vt == .Light_Userdata {
			lua.pop(L, 2)
			return "contract must be pure data: non-data values are not allowed", false
		}
		if vt == .Table {
			if perr, pok := _check_pure_data(L, -1, depth + 1); !pok {
				lua.pop(L, 2)
				return perr, false
			}
		}
		lua.pop(L, 1)
	}
	return "", true
}

@(private = "file")
_parse_guests :: proc(L: ^lua.State, idx: c.int, c: ^proto.Contract, allocator: runtime.Allocator) -> (string, bool) {
	lua.getfield(L, idx, "guests")
	defer lua.pop(L, 1)
	if lua.type(L, -1) == .Nil do return "", true
	if lua.type(L, -1) != .Table do return "guests must be a list of strings", false
	n := int(lua.rawlen(L, -1))
	guests := make([]string, n, allocator)
	for i in 1 ..= n {
		lua.rawgeti(L, -1, lua.Integer(i))
		if lua.type(L, -1) != .String {
			lua.pop(L, 1)
			return "guests must contain strings", false
		}
		guests[i - 1] = strings.clone(lua.tostring(L, -1), allocator)
		lua.pop(L, 1)
	}
	c.guests = guests
	return "", true
}

@(private = "file")
_parse_allow :: proc(L: ^lua.State, idx: c.int, res: ^Contract_Validation_Result, allocator: runtime.Allocator) -> (string, bool) {
	lua.getfield(L, idx, "allow")
	defer lua.pop(L, 1)
	if lua.type(L, -1) != .Table do return "contract missing 'allow' table", false
	c_idx := lua.gettop(L)

	res.contract.spawn = {omitted = true}
	res.contract.observe = {omitted = true}
	res.contract.act = {omitted = true}
	res.contract.kill = {omitted = true}
	res.contract.shape = {omitted = true}
	res.contract.message = {omitted = true}

	lua.pushnil(L)
	for lua.next(L, c_idx) != 0 {
		k := lua.tostring(L, -2)
		if perr, pok := _parse_allow_entry(L, k, res, allocator); !pok {
			lua.pop(L, 2)
			return perr, false
		}
		lua.pop(L, 1)
	}
	return "", true
}

@(private = "file")
_parse_allow_entry :: proc(L: ^lua.State, k: string, res: ^Contract_Validation_Result, allocator: runtime.Allocator) -> (string, bool) {
	if k == "layout" || k == "render" {
		append(&res.warnings, fmt.tprintf("warning: '%s' does not require a grant (ignored)", k))
		return "", true
	}
	if lua.type(L, -1) != .Table {
		return fmt.tprintf("class '%s' must be a table", k), false
	}
	if _table_count(L, -1) == 0 {
		field := "max" if k == "spawn" else "sessions"
		return fmt.tprintf("class '%s': field '%s' is required (cannot be empty)", k, field), false
	}
	if k == "spawn" {
		return _parse_spawn(L, -1, &res.contract.spawn)
	}
	cls, cok := proto.grant_class_from_string(k)
	if !cok do return fmt.tprintf("unknown grant class '%s'", k), false

	entry: proto.Entry(proto.Sess_Rule)
	if rerr, rok := _parse_sess_rule(L, -1, k, &entry, allocator); !rok {
		return rerr, false
	}
	#partial switch cls {
	case .Observe: res.contract.observe = entry
	case .Act:     res.contract.act = entry
	case .Kill:    res.contract.kill = entry
	case .Shape:   res.contract.shape = entry
	case .Message: res.contract.message = entry
	}
	return "", true
}
