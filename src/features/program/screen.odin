package feature_program

// A screen in Lua: an immutable userdata over one snapshot (p:snapshot,
// p:screen_load). Fields: cols, rows, gen, cursor {row, col, visible}, alt,
// title, process, prompt (OSC 133 state), status {state, app, kind, msg}.
// Methods: line(n), lines(), cell(row, col), history(), elements() (marked,
// then inferred). Rows and columns are 1-based.

import "base:runtime"
import "core:c"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import lua "../../platform/lua"
import proto "../../../packages/session_wire"
import model "../../../packages/headless/elements"
import codec "../../../packages/ipc/codec"

@(private = "file")
SCREEN_MT_KEY :: "term.screen"

// Screen_Ref: what the userdata holds; everything lives in its arena.
@(private = "file")
Screen_Ref :: struct {
	arena:    virtual.Arena,
	screen:   model.Screen,
	elements: []model.Element,
	ready:    bool, // elements found (lazily)
}

// push_screen pushes a screen for a snapshot payload (MSG_SNAPSHOT_RESULT,
// or JSON saved by `termctl snapshot --save`). The payload is copied
// into the screen's own arena: the screen outlives the frame it came in. On
// false nothing is left on the stack.
push_screen :: proc(L: ^lua.State, payload: []u8, json := false) -> bool {
	ref := (^Screen_Ref)(lua.newuserdatauv(L, size_of(Screen_Ref), 0))
	ref^ = {}
	_push_screen_mt(L)
	lua.setmetatable(L, -2) // from here __gc frees the arena
	if virtual.arena_init_growing(&ref.arena) != nil {
		lua.pop(L, 1)
		return false
	}
	a := virtual.arena_allocator(&ref.arena)
	data := make([]u8, len(payload), a)
	copy(data, payload)
	snap: proto.Snapshot
	if json {
		ok: bool
		snap, ok = model.snapshot_parse(data, a)
		if !ok {
			lua.pop(L, 1)
			return false
		}
	} else {
		r := codec.wire_reader(data)
		snap = proto.dec_snapshot(&r, a)
		if !codec.wr_done(&r) {
			lua.pop(L, 1)
			return false
		}
	}
	ref.screen = model.screen_build(snap, a)
	return true
}

@(private = "file")
_push_screen_mt :: proc "c" (L: ^lua.State) {
	if lua.getfield(L, lua.REGISTRYINDEX, SCREEN_MT_KEY) == .Table do return
	lua.pop(L, 1)
	lua.createtable(L, 0, 3)
	lua.pushcfunction(L, _screen_index)
	lua.setfield(L, -2, "__index")
	lua.pushcfunction(L, _screen_gc)
	lua.setfield(L, -2, "__gc")
	lua.pushcfunction(L, _screen_newindex)
	lua.setfield(L, -2, "__newindex")
	lua.pushvalue(L, -1)
	lua.setfield(L, lua.REGISTRYINDEX, SCREEN_MT_KEY)
}

@(private = "file")
_screen_gc :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	ref := (^Screen_Ref)(lua.touserdata(L, 1))
	if ref != nil do virtual.arena_destroy(&ref.arena)
	return 0
}

@(private = "file")
_screen_newindex :: proc "c" (L: ^lua.State) -> c.int {
	return screen_fail(L, "a screen is read-only")
}

// screen_ref_of: the screen at idx, or nil when it is not one.
screen_ref_of :: proc "c" (L: ^lua.State, idx: c.int) -> ^model.Screen {
	if lua.getmetatable(L, idx) == 0 do return nil
	_push_screen_mt(L)
	same := lua.rawequal(L, -1, -2) != 0
	lua.pop(L, 2)
	if !same do return nil
	return &(^Screen_Ref)(lua.touserdata(L, idx)).screen
}

// screen_elements_of: the screen's elements, found once.
screen_elements_of :: proc(L: ^lua.State, idx: c.int) -> []model.Element {
	ref := (^Screen_Ref)(lua.touserdata(L, idx))
	if !ref.ready {
		ref.elements = model.screen_elements(&ref.screen, virtual.arena_allocator(&ref.arena))
		ref.ready = true
	}
	return ref.elements
}

@(private = "file")
_screen_index :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	s := screen_ref_of(L, 1)
	if s == nil do return screen_fail(L, "not a screen")
	key := lua.tostring(L, 2)
	if push_screen_field(L, s, key) do return 1
	if fn := screen_method(key); fn != nil {
		lua.pushcfunction(L, fn)
		return 1
	}
	lua.pushnil(L)
	return 1
}

screen_fail :: proc "c" (L: ^lua.State, msg: string) -> c.int {
	lua.pushstring(L, msg)
	return lua.error(L)
}

// op_screen_load: p:screen_load(path), a snapshot saved as JSON.
op_screen_load :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	path := program_path(pg, lua.tostring(L, 2))
	if !strings.has_suffix(path, ".json") do return 0, "screen_load reads a snapshot saved with termctl <target> snapshot --save (.json)"
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return 0, strings.concatenate({"screen_load: ", path, ": ", os.error_string(err)}, context.temp_allocator)
	if !push_screen(L, data, json = true) do return 0, strings.concatenate({"screen_load: ", path, " is not a snapshot"}, context.temp_allocator)
	return 1, ""
}

// push_snapshot: a SNAPSHOT_RESULT answer as a screen.
push_snapshot :: proc(L: ^lua.State, payload: []u8) -> bool { return push_screen(L, payload) }
