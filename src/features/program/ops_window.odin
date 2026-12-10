package feature_program

// App path window layout operations for program p.
// Part of Tier 2 Derived Services (src/features/program/*).

import "core:c"
import "core:fmt"
import "core:strings"
import "core:time"
import ctrl_feat "../control"
import proto "../session_proto"
import ipc "../../../packages/ipc"
import lua "../../platform/lua"

WINDOW_BUSY_TRIES :: 5

op_tab_new :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	sid, has_sid := _opt_u32(L, 2, "session")
	vid, has_vid := _opt_u32(L, 2, "view")
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "tab new")
	if has_vid do fmt.sbprintf(&b, " --view %d", vid)
	if has_sid do fmt.sbprintf(&b, " --session %d", sid)
	return 0, _window_send(strings.to_string(b))
}

op_pane_split :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	sid, has_sid := _opt_u32(L, 2, "session")
	tid, has_tid := _opt_u32(L, 2, "tab")
	lua.getfield(L, 2, "dir")
	dir := lua.tostring(L, -1) if lua.type(L, -1) == .String else ""
	lua.pop(L, 1)
	if len(dir) == 0 {
		lua.getfield(L, 2, "direction")
		dir = lua.tostring(L, -1) if lua.type(L, -1) == .String else "h"
		lua.pop(L, 1)
	}
	switch dir {
	case "h", "horizontal", "right": dir = "h"
	case "v", "vertical", "down":     dir = "v"
	case: return 0, fmt.tprintf("pane split: invalid direction %q", dir)
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "pane split")
	if has_tid do fmt.sbprintf(&b, " --tab %d", tid)
	fmt.sbprintf(&b, " --dir %s", dir)
	if has_sid do fmt.sbprintf(&b, " --session %d", sid)
	return 0, _window_send(strings.to_string(b))
}

op_window :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	lua.rawgeti(L, 2, 1)
	verb := lua.tostring(L, -1)
	lua.pop(L, 1)
	sid, has_sid := _window_session(L)
	cmd: string
	switch verb {
	case "split":
		lua.getfield(L, 2, "direction")
		dir := lua.tostring(L, -1) if lua.type(L, -1) == .String else "h"
		lua.pop(L, 1)
		switch dir {
		case "right", "horizontal", "h": dir = "h"
		case "down", "vertical", "v":     dir = "v"
		case "left", "up":               dir = "h" if dir == "left" else "v"
		case: return 0, fmt.tprintf("window split: direction %q is not right, down, left or up", dir)
		}
		cmd = fmt.tprintf("pane split --dir %s --session %d", dir, sid) if has_sid else fmt.tprintf("pane split --dir %s", dir)
	case "tab":    cmd = fmt.tprintf("tab new --session %d", sid) if has_sid else "tab new"
	case "show":   cmd = "ping"
	case "attach":
		if !has_sid do return 0, "window attach needs a session"
		cmd = fmt.tprintf("tab new --session %d", sid)
	case: return 0, fmt.tprintf("window: %q is not split, tab, show or attach", verb)
	}
	return 0, _window_send(cmd)
}

@(private = "file")
_opt_u32 :: proc(L: ^lua.State, idx: c.int, field: cstring) -> (u32, bool) {
	lua.getfield(L, idx, field)
	defer lua.pop(L, 1)
	if lua.type(L, -1) != .Number do return 0, false
	v := lua.tointegerx(L, -1, nil)
	if v <= 0 || v > 0xFFFF_FFFF do return 0, false
	return u32(v), true
}

@(private = "file")
_window_session :: proc(L: ^lua.State) -> (u32, bool) {
	return _opt_u32(L, 2, "session")
}

@(private = "file")
_window_send :: proc(cmd: string) -> string {
	at_buf: [256]u8
	at, aerr := proto.control_endpoint(at_buf[:])
	if aerr.kind != .None do return "window: the GUI is not available"
	reply_buf: [proto.CONTROL_MAX_REPLY]u8
	reply: string
	err: ipc.Error
	backoff := 25 * time.Millisecond
	for attempt in 0 ..< WINDOW_BUSY_TRIES {
		reply, err = ipc.line_call(at, cmd, reply_buf[:])
		if err.kind != .None || reply != "err busy\n" || attempt == WINDOW_BUSY_TRIES - 1 do break
		time.sleep(backoff)
		backoff *= 2
	}
	if err.kind == .No_Server do return "window: the GUI is not running"
	if err.kind != .None do return fmt.tprintf("window: %s", err.reason if len(err.reason) > 0 else ipc.error_message(err))
	ok, code, msg, _, well_formed := ctrl_feat.control_split_reply(reply)
	if well_formed && ok do return ""
	if len(msg) > 0 do return fmt.tprintf("window: %s", msg)
	if len(code) > 0 do return fmt.tprintf("window: %s", code)
	return "window: the GUI gave a malformed reply"
}
