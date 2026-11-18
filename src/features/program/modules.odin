package feature_program

// `require` in a program: Term's built-in packages (term.*, Lua compiled into
// the binary), else <name>.lua (dots are directories) from the program's own
// directory, then ./.term/programs, then ~/.config/term/programs. Each module
// loads once; a module runs as plain Lua and reaches Term only through the p
// it is handed.

import "base:runtime"
import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"
import lua "../../platform/lua"

@(private = "file")
LOADED_KEY :: "term.program.loaded"

@(private = "file")
_BUILTIN := [?]struct {
	name:   string,
	source: string,
}{
	{"term.flow", #load("lua/term/flow.lua", string)},
	{"term.input", #load("lua/term/input.lua", string)},
	{"term.json", #load("lua/term/json.lua", string)},
	{"term.screen", #load("lua/term/screen.lua", string)},
	{"term.status", #load("lua/term/status.lua", string)},
	{"term.transport", #load("lua/term/transport.lua", string)},
	{"term.ui", #load("lua/term/ui.lua", string)},
}

builtin_module_names :: proc() -> []string {
	names := make([]string, len(_BUILTIN), context.temp_allocator)
	for b, i in _BUILTIN do names[i] = b.name
	return names
}

// modules_install sets the global require; dirs are searched in order.
modules_install :: proc(pg: ^Program) {
	L := pg.vm.L
	lua.newtable(L)
	lua.setfield(L, lua.REGISTRYINDEX, LOADED_KEY)
	lua.pushcfunction(L, _require)
	lua.setglobal(L, "require")
}

@(private = "file")
_loading: u8 // loaded[name] while name loads

@(private = "file")
_require :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	name := strings.clone(lua.tostring(L, 1), context.temp_allocator)
	lua.getfield(L, lua.REGISTRYINDEX, LOADED_KEY)
	cname := strings.clone_to_cstring(name, context.temp_allocator)
	#partial switch lua.getfield(L, -1, cname) {
	case .Nil:
	case .Light_Userdata:
		lua.pushstring(L, strings.concatenate({"module '", name, "' requires itself (a require cycle)"}, context.temp_allocator))
		return lua.error(L)
	case: return 1
	}
	lua.pop(L, 1)
	lua.pushlightuserdata(L, &_loading)
	lua.setfield(L, -2, cname) // a cycle finds this
	if err, ok := _module_load(L, name); !ok {
		lua.pushnil(L)
		lua.setfield(L, -2, cname)
		lua.pushstring(L, err)
		return lua.error(L)
	}
	lua.pushvalue(L, -1)
	lua.setfield(L, -3, cname) // loaded[name] = module
	return 1
}

// _module_load pushes the module's value (true when it returns nothing).
@(private = "file")
_module_load :: proc(L: ^lua.State, name: string) -> (err: string, ok: bool) {
	source, chunk: string
	if source, chunk, err, ok = _module_find(program_of(L), name); !ok do return
	cchunk := strings.clone_to_cstring(chunk, context.temp_allocator)
	if lua.luaL_loadbufferx(L, raw_data(source), c.size_t(len(source)), cchunk, "t") != lua.OK do return vm_pop_error(L), false
	lua.pushstring(L, name)
	if lua.pcall(L, 1, 1, 0) != lua.OK do return vm_pop_error(L), false
	if lua.type(L, -1) == .Nil {
		lua.pop(L, 1)
		lua.pushboolean(L, 1)
	}
	return "", true
}

@(private = "file")
_module_find :: proc(pg: ^Program, name: string) -> (source, chunk: string, err: string, ok: bool) {
	if !_module_name_ok(name) {
		return "", "", strings.concatenate({"module '", name, "': a name is a-z, 0-9 and _, parts joined by dots"}, context.temp_allocator), false
	}
	for b in _BUILTIN do if b.name == name do return b.source, strings.concatenate({"=", name}, context.temp_allocator), "", true
	if strings.has_prefix(name, "term.") {
		return "", "", strings.concatenate({"module '", name, "' is not one of Term's packages"}, context.temp_allocator), false
	}
	rel, _ := strings.replace_all(name, ".", "/", context.temp_allocator)
	file := strings.concatenate({rel, ".lua"}, context.temp_allocator)
	for dir in pg.dirs {
		path, _ := filepath.join({dir, file}, context.temp_allocator)
		data, read_err := os.read_entire_file(path, context.temp_allocator)
		if read_err != nil do continue
		return string(data), strings.concatenate({"@", path}, context.temp_allocator), "", true
	}
	return "", "", strings.concatenate({"module '", name, "' not found (looked in the program's directory, ./.term/programs and ~/.config/term/programs)"}, context.temp_allocator), false
}

@(private = "file")
_module_name_ok :: proc(name: string) -> bool {
	if len(name) == 0 || name[0] == '.' || name[len(name) - 1] == '.' || strings.contains(name, "..") do return false
	for ch in name {
		switch ch {
		case 'a' ..= 'z', '0' ..= '9', '_', '.':
		case: return false
		}
	}
	return true
}
