package feature_program

// term.define: what a Lua file returns is the one thing Term's native side
// knows about Lua. program_run loads the file in the sandbox, hands its main
// a p, and carries out every effect main asks for (loop.odin) until it ends.
// When the manifest declares `allow`, core_link narrows the program's link to
// core.sock with MSG_NARROW (self-confining program).

import "core:c"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:time"
import ipc "../../../packages/ipc"
import pty "../../../packages/pty"
import wait "../../../packages/wait"
import lua "../../platform/lua"
import proto "../../../packages/session_wire"

PROGRAM_KEY :: "term.program.native"
MODULE_KEY :: "term.program.module" // program.lua's table (run, help, describe, is_define, has_main)

Run_Opts :: struct {
	stdin, stdout, stderr: posix.FD,
	cwd, home:             string,
	shell:                 string, // what session_open runs without argv
	session:               u32,    // the term session it runs in (0 = none): p.session_id, what its requests come from
	term:                  string, // the termctl executable running it: p.term ("" = "termctl" on PATH)
	contract:              Maybe(proto.Contract),
}

Program :: struct {
	vm:            ^Vm,
	opts:          Run_Opts,
	name:          string, // owned: manifest name or basename without .lua
	has_main:      bool,
	contract_keep: proto.Contract_Keep, // keeps effective self-confining contract alive for the run
	dirs:          [dynamic]string, // require looks here (owned)
	ops:           [dynamic]Op,
	done:          [dynamic]Op_Done,
	next_op:       u64,
	raw:           bool,
	tty_dev:       pty.Tty,
	tty:           pty.Tty_Saved,
	core:          ipc.Client, // the link to the session core (core.odin)
	core_open:     bool,
}

@(private = "file")
_KERNEL :: #load("lua/kernel.lua", string)
@(private = "file")
_HANDLE :: #load("lua/handle.lua", string)
@(private = "file")
_PROGRAM :: #load("lua/program.lua", string)

program_of :: proc "contextless" (L: ^lua.State) -> ^Program {
	lua.getfield(L, lua.REGISTRYINDEX, PROGRAM_KEY)
	pg := (^Program)(lua.touserdata(L, -1))
	lua.pop(L, 1)
	return pg
}

// Open_State: how loading a program file went.
Open_State :: enum u8 {
	Ok,
	Failed,      // it does not load (err says why)
	Not_Program, // it loads but returns something else (a module or non-runnable define)
}

// program_open loads the kernel and the term.define file at path, leaving the
// term.define value on the stack. Does NOT execute `main`.
program_open :: proc(path: string, opts: Run_Opts) -> (pg: ^Program, err: string, state: Open_State) {
	ok: bool
	state = .Failed
	pg = new(Program)
	pg.opts = opts
	in_s := wait.Stream{_raw = uintptr(opts.stdin) + 1} if opts.stdin >= 0 else {}
	out_s := wait.Stream{_raw = uintptr(opts.stdout) + 1} if opts.stdout >= 0 else {}
	pg.tty_dev, _ = pty.tty_from_stream(in_s, out_s)
	vm, vok := vm_open()
	if !vok {
		free(pg)
		return nil, "cannot start Lua", .Failed
	}
	pg.vm = vm
	for d in program_dirs(opts, filepath.dir(path)) do append(&pg.dirs, strings.clone(d))
	L := vm.L
	lua.pushlightuserdata(L, pg)
	lua.setfield(L, lua.REGISTRYINDEX, PROGRAM_KEY)
	modules_install(pg)
	if err, ok = _kernel_load(pg); !ok do return
	data, rerr, rok := _read_bounded_file(path, context.temp_allocator)
	if !rok do return pg, rerr, .Failed
	if err, ok = vm_load(vm, string(data), strings.concatenate({"@", path}, context.temp_allocator)); !ok do return
	if err, ok = vm_call(vm, 0, 1); !ok do return
	if !_module_bool(L, "is_define", -1) {
		lua.pop(L, 1)
		return pg, strings.concatenate({path, " does not return term.define{…}"}, context.temp_allocator), .Not_Program
	}

	val := define_validate_table(L, -1, context.temp_allocator)
	if !val.ok {
		lua.pop(L, 1)
		return pg, val.err, .Failed
	}
	pg.has_main = val.has_main
	fallback := strings.trim_suffix(filepath.base(path), ".lua")
	pg.name = strings.clone(val.name if len(val.name) > 0 else fallback)

	if val.has_allow {
		eff := val.contract
		if val.has_expires_at {
			now := time.to_unix_nanoseconds(time.now())
			if now >= val.expires_at {
				lua.pop(L, 1)
				return pg, "self-confining contract has expired", .Failed
			}
			left := time.Duration(val.expires_at - now)
			_cap_expiry := proc(omitted: bool, e: ^proto.Expiry_Field, limit: time.Duration) {
				if omitted do return
				if e.duration == 0 || e.duration > limit do e.duration = limit
			}
			_cap_expiry(eff.spawn.omitted, &eff.spawn.rule.expiry, left)
			_cap_expiry(eff.observe.omitted, &eff.observe.rule.expiry, left)
			_cap_expiry(eff.act.omitted, &eff.act.rule.expiry, left)
			_cap_expiry(eff.kill.omitted, &eff.kill.rule.expiry, left)
			_cap_expiry(eff.shape.omitted, &eff.shape.rule.expiry, left)
		}
		if outer, has_outer := opts.contract.?; has_outer {
			eff = proto.contract_intersect(outer, eff, .Local, context.temp_allocator)
		}
		kept, fits := proto.contract_keep(&pg.contract_keep, eff)
		if !fits {
			lua.pop(L, 1)
			return pg, "self-confining contract exceeds core limits", .Failed
		}
		pg.opts.contract = kept
	}
	return pg, "", .Ok
}

program_close :: proc(pg: ^Program) {
	if pg == nil do return
	if pg.raw do pty.tty_raw_exit(pg.tty_dev, &pg.tty)
	core_close(pg, "the program ended") // its leases end with the link
	ops_destroy(pg)
	vm_close(pg.vm)
	delete(pg.name)
	for d in pg.dirs do delete(d)
	delete(pg.dirs)
	free(pg)
}

// program_run runs the program at path with argv; its exit code.
program_run :: proc(path: string, argv: []string, opts: Run_Opts) -> int {
	pg, err, state := program_open(path, opts)
	defer program_close(pg)
	if state != .Ok {
		_ = write_all(opts.stderr, transmute([]u8)strings.concatenate({"termctl program run: ", err, "\n"}, context.temp_allocator))
		return 1
	}
	L := pg.vm.L
	T := lua.newthread(L)
	lua.getfield(L, lua.REGISTRYINDEX, MODULE_KEY)
	lua.getfield(L, -1, "run")
	lua.rotate(L, -2, 1)
	lua.pop(L, 1) // the define, T, run
	lua.pushvalue(L, -3)
	lua.createtable(L, c.int(len(argv)), 0)
	for a, i in argv {
		lua.pushstring(L, a)
		lua.rawseti(L, -2, lua.Integer(i + 1))
	}
	lua.createtable(L, 0, 6)
	lua.pushstring(L, pg.name)
	lua.setfield(L, -2, "name")
	lua.pushstring(L, opts.term if len(opts.term) > 0 else "termctl")
	lua.setfield(L, -2, "term")
	lua.pushstring(L, opts.cwd)
	lua.setfield(L, -2, "cwd")
	lua.pushstring(L, opts.home)
	lua.setfield(L, -2, "home")
	if opts.session != 0 do set_int(L, "session", int(opts.session))
	if c, has_c := pg.opts.contract.?; has_c {
		contract_push_table(L, c)
		lua.setfield(L, -2, "contract")
	}
	lua.xmove(L, T, 4)
	return program_loop(pg, T)
}

// program_text: the program's help (help) or description as JSON.
// Returns .Not_Program when a term.define file has no `main` (e.g. peer/grant only).
program_text :: proc(path: string, opts: Run_Opts, help: bool, allocator := context.allocator) -> (text: string, err: string, state: Open_State) {
	pg, oerr, ostate := program_open(path, opts)
	defer program_close(pg)
	if ostate != .Ok do return "", strings.clone(oerr, allocator), ostate
	if !pg.has_main do return "", strings.clone("term.define has no main(p, args)", allocator), .Not_Program
	L := pg.vm.L
	lua.getfield(L, lua.REGISTRYINDEX, MODULE_KEY)
	lua.getfield(L, -1, "help" if help else "describe")
	lua.pushvalue(L, -3)
	nargs: c.int = 2
	if help {
		lua.pushstring(L, pg.name)
	} else {
		lua.pushstring(L, path)
		lua.pushstring(L, pg.name)
		nargs = 3
	}
	cerr, cok := vm_call(pg.vm, nargs, 1)
	if !cok do return "", strings.clone(cerr, allocator), .Failed
	return strings.clone(lua.tostring(L, -1), allocator), "", .Ok
}

// _kernel_load runs kernel.lua, handle.lua and program.lua (term.define).
@(private = "file")
_kernel_load :: proc(pg: ^Program) -> (err: string, ok: bool) {
	L, vm := pg.vm.L, pg.vm
	if err, ok = vm_load(vm, _KERNEL, "=term.kernel"); !ok do return
	ops_push_native(L)
	if err, ok = vm_call(vm, 1, 1); !ok do return // K
	if err, ok = vm_load(vm, _HANDLE, "=term.handle"); !ok do return
	lua.pushvalue(L, -2)
	ops_push_native(L)
	if err, ok = vm_call(vm, 2, 1); !ok do return // handle
	if err, ok = vm_load(vm, _PROGRAM, "=term.program"); !ok do return
	lua.rotate(L, -3, 1) // K handle program.lua → program.lua K handle
	if err, ok = vm_call(vm, 2, 1); !ok do return
	lua.setfield(L, lua.REGISTRYINDEX, MODULE_KEY)
	return "", true
}

@(private = "file")
_module_bool :: proc(L: ^lua.State, fn: cstring, idx: c.int) -> bool {
	at := lua.absindex(L, idx)
	lua.getfield(L, lua.REGISTRYINDEX, MODULE_KEY)
	lua.getfield(L, -1, fn)
	lua.pushvalue(L, at)
	ok := lua.pcall(L, 1, 1, 0) == lua.OK && lua.toboolean(L, -1) != 0
	lua.pop(L, 2)
	return ok
}
