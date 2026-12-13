package feature_program

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import lua "../../platform/lua"
import proto "../../../packages/session_wire"

X25519_PREFIX :: "x25519:"
X25519_B64_LEN :: 43 // 32 bytes in unpadded standard base64 (bridge/auth/src/lib.rs)

Contract_Validation_Result :: struct {
	name:           string,
	peer_key:       string,
	has_peer:       bool,
	has_allow:      bool,
	has_main:       bool,
	has_expires_at: bool,
	expires_at:     i64,
	contract:       proto.Contract,
	warnings:       [dynamic]string,
	err:            string,
	ok:             bool,
}

contract_load :: proc(path: string, allocator := context.temp_allocator) -> Contract_Validation_Result {
	info, serr := os.stat(path, context.temp_allocator)
	if serr != nil {
		return {err = fmt.tprintf("%s: %s", path, os.error_string(serr))}
	}
	if info.size > READ_FILE_MAX {
		return {err = fmt.tprintf("%s: file exceeds %d MiB limit", path, READ_FILE_MAX / (1024 * 1024))}
	}
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil {
		return {err = fmt.tprintf("%s: %s", path, os.error_string(rerr))}
	}
	return contract_eval(string(data), strings.concatenate({"@", path}, allocator), allocator)
}

contract_eval :: proc(source: string, name: string = "@define", allocator := context.temp_allocator) -> Contract_Validation_Result {
	if len(source) > READ_FILE_MAX {
		return {err = fmt.tprintf("source exceeds %d MiB limit", READ_FILE_MAX / (1024 * 1024))}
	}
	vm, vok := vm_open(budget = 2 * time.Second, mem_cap = 16 * 1024 * 1024)
	if !vok do return {err = "cannot start Lua sandbox"}
	defer vm_close(vm)
	L := vm.L

	_contract_install_runtime(L)
	if err, ok := vm_load(vm, source, name); !ok do return {err = err}
	if err, ok := vm_call(vm, 0, 1); !ok do return {err = err}
	return _contract_validate_stack(L, allocator)
}

// x25519_key_valid checks `x25519:<43-char unpadded standard base64>` (32 bytes),
// matching bridge/auth/src/lib.rs:parse_key_text (STANDARD_NO_PAD).
x25519_key_valid :: proc(s: string) -> bool {
	if !strings.has_prefix(s, X25519_PREFIX) do return false
	b64 := s[len(X25519_PREFIX):]
	if len(b64) != X25519_B64_LEN do return false
	for i in 0 ..< len(b64) {
		v := _b64_val(b64[i])
		if v < 0 do return false
		// 43 * 6 = 258 bits = 32 bytes (256 bits) + 2 trailing zero bits.
		if i == X25519_B64_LEN - 1 && (v & 0x03) != 0 do return false
	}
	return true
}

@(private = "file")
_b64_val :: proc(ch: u8) -> int {
	switch ch {
	case 'A' ..= 'Z': return int(ch - 'A')
	case 'a' ..= 'z': return int(ch - 'a') + 26
	case '0' ..= '9': return int(ch - '0') + 52
	case '+':         return 62
	case '/':         return 63
	}
	return -1
}

@(private = "file")
_define_name_valid :: proc(s: string) -> bool {
	if len(s) == 0 do return false
	if s[0] < 'a' || s[0] > 'z' do return false
	for i in 1 ..< len(s) {
		ch := s[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '-'
		if !ok do return false
	}
	return true
}

@(private = "file")
_contract_install_runtime :: proc(L: ^lua.State) {
	lua.createtable(L, 0, 1)
	lua.pushcfunction(L, _define_constructor)
	lua.setfield(L, -2, "define")
	lua.setglobal(L, "term")

	lua.pushcfunction(L, _contract_require)
	lua.setglobal(L, "require")
}

@(private = "file")
_define_constructor :: proc "c" (L: ^lua.State) -> c.int {
	if lua.type(L, 1) != .Table {
		lua.pushstring(L, "term.define takes a table")
		return lua.error(L)
	}
	lua.createtable(L, 0, 1)
	lua.pushstring(L, "term.define")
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
	if lua.type(L, -1) != .Table do return {err = "does not return a table"}
	if lua.getmetatable(L, -1) == 0 do return {err = "does not return term.define{…}"}
	lua.getfield(L, -1, "__name")
	mt_name := lua.tostring(L, -1)
	lua.pop(L, 2)
	if mt_name != "term.define" do return {err = "does not return term.define{…}"}

	return define_validate_table(L, -1, allocator)
}

// define_validate_table validates a term.define table on the Lua stack without
// ever invoking `main`. Shared by contract_eval and program_open.
@(private)
define_validate_table :: proc(L: ^lua.State, idx: c.int, allocator: runtime.Allocator) -> (res: Contract_Validation_Result) {
	res.warnings = make([dynamic]string, allocator)
	res.contract = proto.contract_nothing()
	abs_idx := lua.absindex(L, idx)

	if ferr, fok := _validate_top_fields(L, abs_idx, &res, allocator); !fok {
		return {err = ferr}
	}
	if perr, pok := _parse_peer(L, abs_idx, &res, allocator); !pok {
		return {err = perr}
	}
	if aerr, aok := _parse_allow(L, abs_idx, &res, allocator); !aok {
		return {err = aerr}
	}
	res.ok = true
	return res
}

@(private = "file")
_validate_top_fields :: proc(L: ^lua.State, idx: c.int, res: ^Contract_Validation_Result, allocator: runtime.Allocator) -> (string, bool) {
	lua.pushnil(L)
	for lua.next(L, idx) != 0 {
		if lua.type(L, -2) != .String {
			lua.pop(L, 2)
			return "term.define: top-level keys must be strings", false
		}
		k := lua.tostring(L, -2)
		vt := lua.type(L, -1)
		switch k {
		case "name":
			if vt != .String {
				lua.pop(L, 2)
				return "term.define: name must be a string", false
			}
			n := lua.tostring(L, -1)
			if !_define_name_valid(n) {
				lua.pop(L, 2)
				return "term.define: name must match a-z, 0-9, _ and -", false
			}
			res.name = strings.clone(n, allocator)
		case "description":
			if vt != .String {
				lua.pop(L, 2)
				return "term.define: description must be a string", false
			}
		case "peer":
			if vt != .Table {
				lua.pop(L, 2)
				return "term.define: peer must be a table", false
			}
			if perr, pok := _check_pure_data(L, -1, 0); !pok {
				lua.pop(L, 2)
				return perr, false
			}
		case "allow":
			if vt != .Table {
				lua.pop(L, 2)
				return "term.define: allow must be a table", false
			}
			if perr, pok := _check_pure_data(L, -1, 0); !pok {
				lua.pop(L, 2)
				return perr, false
			}
		case "args":
			if vt != .Table {
				lua.pop(L, 2)
				return "term.define: args must be a table", false
			}
			if perr, pok := _check_pure_data(L, -1, 0); !pok {
				lua.pop(L, 2)
				return perr, false
			}
		case "main":
			if vt != .Function {
				lua.pop(L, 2)
				return "term.define: main must be a function", false
			}
			res.has_main = true
		case "expires_at":
			if vt != .Number || lua.isinteger(L, -1) == 0 {
				lua.pop(L, 2)
				return "term.define: expires_at must be a non-negative integer", false
			}
			v := i64(lua.tointegerx(L, -1, nil))
			if v < 0 {
				lua.pop(L, 2)
				return "term.define: expires_at must be a non-negative integer", false
			}
			res.has_expires_at = true
			res.expires_at = v
		case:
			err := fmt.tprintf("term.define: unknown field '%s'", k)
			lua.pop(L, 2)
			return err, false
		}
		lua.pop(L, 1)
	}
	return "", true
}

@(private = "file")
_check_pure_data :: proc(L: ^lua.State, idx: c.int, depth: int) -> (string, bool) {
	if depth > 10 do return "contract nesting too deep", false
	actual_idx := lua.absindex(L, idx)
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
_parse_peer :: proc(L: ^lua.State, idx: c.int, res: ^Contract_Validation_Result, allocator: runtime.Allocator) -> (string, bool) {
	lua.getfield(L, idx, "peer")
	defer lua.pop(L, 1)
	if lua.type(L, -1) == .Nil do return "", true
	p_idx := lua.gettop(L)

	key := ""
	has_key := false
	lua.pushnil(L)
	for lua.next(L, p_idx) != 0 {
		if lua.type(L, -2) != .String {
			lua.pop(L, 2)
			return "term.define: peer keys must be strings", false
		}
		k := lua.tostring(L, -2)
		if k != "key" {
			err := fmt.tprintf("term.define: unknown peer field '%s'", k)
			lua.pop(L, 2)
			return err, false
		}
		if lua.type(L, -1) != .String {
			lua.pop(L, 2)
			return "term.define: peer.key must be a string", false
		}
		key = lua.tostring(L, -1)
		has_key = true
		lua.pop(L, 1)
	}
	if !has_key {
		return "term.define: peer.key is required", false
	}
	if !x25519_key_valid(key) {
		return "term.define: peer.key must be a valid x25519:<base64> key", false
	}
	res.has_peer = true
	res.peer_key = strings.clone(key, allocator)
	return "", true
}

@(private = "file")
_parse_allow :: proc(L: ^lua.State, idx: c.int, res: ^Contract_Validation_Result, allocator: runtime.Allocator) -> (string, bool) {
	lua.getfield(L, idx, "allow")
	defer lua.pop(L, 1)
	if lua.type(L, -1) == .Nil {
		res.has_allow = false
		return "", true
	}
	c_idx := lua.gettop(L)
	res.has_allow = true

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
	}
	return "", true
}
