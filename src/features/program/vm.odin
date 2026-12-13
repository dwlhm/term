package feature_program

// The sandbox every program runs in: Lua 5.4 with only the pure standard
// libraries (base without load/dofile/loadfile/print/collectgarbage, string
// without dump, table, math without random, utf8, coroutine), text chunks
// only, a memory cap, and a CPU budget for every stretch the program runs
// before it waits. Lua reaches the world only through p (native ops).

import "base:runtime"
import "core:c"
import "core:c/libc"
import "core:strings"
import "core:time"
import lua "../../platform/lua"

VM_MEMORY_MAX :: 64 * 1024 * 1024
VM_SLICE_BUDGET :: 2 * time.Second // Lua runs this long at most before it waits (an endless loop?)
VM_HOOK_EVERY :: 1000 // instructions between budget checks
VM_REGISTRY_KEY :: "term.program.vm"

Vm :: struct {
	L:        ^lua.State,
	mem_used: int,
	mem_cap:  int,
	budget:   time.Duration,
	deadline: time.Tick, // of the running slice ({}: none)
}

vm_open :: proc(budget := VM_SLICE_BUDGET, mem_cap := VM_MEMORY_MAX) -> (vm: ^Vm, ok: bool) {
	vm = new(Vm)
	vm.mem_cap, vm.budget = mem_cap, budget
	vm.L = lua.newstate(_vm_alloc, vm)
	if vm.L == nil {
		free(vm)
		return nil, false
	}
	lua.pushlightuserdata(vm.L, vm)
	lua.setfield(vm.L, lua.REGISTRYINDEX, VM_REGISTRY_KEY)
	lua.sethook(vm.L, _vm_hook, lua.MASKCOUNT, VM_HOOK_EVERY) // threads made later inherit it
	_vm_open_libs(vm.L)
	return vm, true
}

vm_close :: proc(vm: ^Vm) {
	if vm == nil do return
	if vm.L != nil {
		vm_slice_begin(vm)
		lua.close(vm.L)
	}
	free(vm)
}

// vm_slice_begin starts the budget of one stretch of Lua; vm_slice_end ends it.
vm_slice_begin :: proc(vm: ^Vm) { vm.deadline = time.tick_add(time.tick_now(), vm.budget) }
vm_slice_end :: proc(vm: ^Vm) { vm.deadline = {} }

// vm_load pushes the function a text chunk compiles to.
vm_load :: proc(vm: ^Vm, source: string, name: string) -> (err: string, ok: bool) {
	cname := strings.clone_to_cstring(name, context.temp_allocator)
	if lua.luaL_loadbufferx(vm.L, raw_data(source), c.size_t(len(source)), cname, "t") != lua.OK {
		return vm_pop_error(vm.L), false
	}
	return "", true
}

// vm_call calls the function below nargs arguments within one slice.
vm_call :: proc(vm: ^Vm, nargs, nresults: c.int) -> (err: string, ok: bool) {
	vm_slice_begin(vm)
	status := lua.pcall(vm.L, nargs, nresults, 0)
	vm_slice_end(vm)
	if status == lua.OK do return "", true
	return vm_pop_error(vm.L), false
}

// vm_pop_error turns the error on top of the stack into text (temp) and pops it.
vm_pop_error :: proc(L: ^lua.State) -> string {
	msg := strings.clone(lua.tostring(L, -1), context.temp_allocator)
	if len(msg) == 0 do msg = "error object is not a string"
	lua.pop(L, 1)
	return msg
}

@(private = "file")
_vm_open_libs :: proc(L: ^lua.State) {
	libs := [?]struct {
		name: cstring,
		open: lua.CFunction,
	}{{"_G", lua.luaopen_base}, {"string", lua.luaopen_string}, {"table", lua.luaopen_table}, {"math", lua.luaopen_math}, {"utf8", lua.luaopen_utf8}, {"coroutine", lua.luaopen_coroutine}}
	for lib in libs {
		lua.luaL_requiref(L, lib.name, lib.open, 1)
		lua.pop(L, 1)
	}
	for name in ([?]cstring{"dofile", "loadfile", "load", "print", "collectgarbage"}) {
		lua.pushnil(L)
		lua.setglobal(L, name)
	}
	_vm_drop(L, "string", {"dump"})
	_vm_drop(L, "math", {"random", "randomseed"}) // what a program does stays the same run to run
}

@(private = "file")
_vm_drop :: proc(L: ^lua.State, lib: cstring, names: []cstring) {
	lua.getglobal(L, lib)
	for name in names {
		lua.pushnil(L)
		lua.setfield(L, -2, name)
	}
	lua.pop(L, 1)
}

@(private = "file")
_vm_alloc :: proc "c" (ud, ptr: rawptr, osize, nsize: c.size_t) -> rawptr {
	vm := (^Vm)(ud)
	// osize is a type tag, not a size, when ptr is nil.
	old := int(osize) if ptr != nil else 0
	if nsize == 0 {
		libc.free(ptr)
		vm.mem_used -= old
		return nil
	}
	if vm.mem_used - old + int(nsize) > vm.mem_cap do return nil // Lua raises "not enough memory"
	p := libc.realloc(ptr, nsize)
	if p != nil do vm.mem_used += int(nsize) - old
	return p
}

@(private = "file")
_vm_hook :: proc "c" (L: ^lua.State, ar: rawptr) {
	lua.getfield(L, lua.REGISTRYINDEX, VM_REGISTRY_KEY)
	vm := (^Vm)(lua.touserdata(L, -1))
	lua.pop(L, 1)
	program_check_stop(L)
	if vm == nil || vm.deadline == {} || time.tick_diff(vm.deadline, time.tick_now()) < 0 do return
	vm.deadline = time.tick_add(time.tick_now(), vm.budget) // the rest of the slice (other fibers) gets a budget again
	context = runtime.default_context()
	lua.pushstring(L, "ran over its CPU budget without waiting (an endless loop?)")
	lua.error(L)
}
